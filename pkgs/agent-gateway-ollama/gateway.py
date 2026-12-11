"""agent-gateway-ollama: Ollama behind the agent-gateway contract
(agent-stacks spec proposal 0002, section 7).

The contract itself is agent_gateway.py, shared with the other
agent-gateway-* packages; this is what is particular to Ollama, which
reads models from its own store alone: serve imports them through its
API once it answers, as links to the weights, not copies.
"""

import hashlib
import json
import os
import re
import sys
import urllib.error
import urllib.parse
import urllib.request
from pathlib import Path

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import agent_gateway as ag  # noqa: E402
from agent_gateway import Skip  # noqa: E402

# Filled in by the package build.
OLLAMA = "@ollama@"
VERSION = "@version@"
PLATFORMS = json.loads("""@platforms@""")

NAME = "agent-gateway-ollama"
SERVER = "Ollama"
FORMATS = json.loads("""@formats@""")  # filled in, from passthru.agentGateway
# What Ollama serves itself, at these paths under /v1 (server/routes.go:
# /v1/messages, /v1/chat/completions, /v1/responses).
PROTOCOLS = ["anthropic-messages", "openai-chat-completions", "open-responses"]
# Ollama's own port, so that launch finds an Ollama.app already
# running there when nothing names a URL.
DEFAULT_PORT = 11434
DESCRIBE_EXTRA = {}
HEALTH_PATH = "/api/version"
# The layouts whose entry can be handed to Ollama as one file.
LAYOUTS = ["plain", "hf-cache"]
SPLIT_RE = re.compile(r"-(\d{5})-of-(\d{5})\.gguf$")
SHA256_RE = re.compile(r"[0-9a-f]{64}")
# Ollama's model name parts (types/model/name.go): letters, digits and
# '_' first, then '-', '_' and '.' too ('.' not in a namespace), at
# most 80 bytes.
NAME_PART_RE = re.compile(r"[A-Za-z0-9_][A-Za-z0-9_.-]{0,79}")
NAMESPACE_RE = re.compile(r"[A-Za-z0-9_][A-Za-z0-9_-]{0,79}")
# How llama.cpp names a GGUF in the Hugging Face cache
# (common/download.cpp, get_gguf_split_info and is_listed_model): the
# quantisation is the last '-' or '.' part of the name less .gguf and
# any -NNNNN-of-NNNNN, upper-cased; sidecars are not models.
LLAMA_SPLIT_RE = re.compile(r"^(.+)-([0-9]{5})-of-([0-9]{5})$", re.I)
LLAMA_TAG_RE = re.compile(r"[-.]([A-Z0-9_]+)$", re.I)
SIDECARS = ("mmproj", "mtp-", "dflash-", "eagle3-", "dspark-")
# Requests to Ollama's API: a create reads the GGUF's header.
API_TIMEOUT = 300


def id_problem(mid):
    """A carried model is created under its ID, which Ollama must take
    as a model name."""
    if not NAME_PART_RE.fullmatch(mid):
        return ("is not a name Ollama takes (letters, digits, '_', '-' and '.', "
                "starting with a letter, digit or '_', at most 80)")
    return None


def memory_limit():
    """Ollama reports no memory before it loads a model: the flat rule."""
    return ag.metal_memory_limit(lambda: 0)


def check_files(d, m, mid):
    ag.check_format_and_platform(m)
    layout = m.get("layout", "plain")
    if layout not in LAYOUTS:
        raise Skip("layout", f"layout {layout!r} cannot be handed to Ollama ({', '.join(LAYOUTS)})")
    entry = ag.check_entry(m)
    ep = d / entry
    if not ep.exists():  # follows every link, so a dangling one is caught
        raise Skip("weights", f"entry {entry} is missing")
    if not ep.is_file() or ep.suffix != ".gguf":
        raise Skip("weights", f"entry {entry} is not a .gguf file")
    sm = SPLIT_RE.search(ep.name)
    if sm and sm.group(1) != "00001":
        raise Skip("weights", f"entry {entry} is not the first shard of a split GGUF")
    weights = ag.check_listed_files(ep.parent, m)
    if weights is None:
        weights = ep.stat().st_size
    ag.check_memory(weights, memory_limit())
    ctx = (m.get("config") or {}).get("contextLength")
    declared = {}
    for f in m.get("files") or []:
        if isinstance(f.get("sha256"), str) and SHA256_RE.fullmatch(f["sha256"]):
            declared[(ep.parent / f["path"]).absolute()] = f["sha256"]
    return {"id": mid, "entry": ep, "sha256": declared,
            "contextLength": ctx if isinstance(ctx, int) and not isinstance(ctx, bool) and ctx > 0 else None}


def model_files(entry):
    """The files Ollama is handed for a GGUF: every shard of a split
    one, and the first mmproj beside it, which Ollama takes for the
    projector."""
    sm = SPLIT_RE.search(entry.name)
    if sm:
        stem = entry.name[:sm.start()]
        files = sorted(f for f in entry.parent.glob(f"{stem}-*-of-{sm.group(2)}.gguf") if SPLIT_RE.search(f.name))
    else:
        files = [entry]
    files += sorted(entry.parent.glob("mmproj*.gguf"))[:1]
    return files


def digest(path, declared=None):
    """The sha256 of path's contents: as model.json gives it, else as
    the Hugging Face cache names the blob it links to, else hashed."""
    if declared and path.absolute() in declared:
        return declared[path.absolute()]
    named = hf_blob_digest(path)
    if named:
        return named
    real = path.resolve()
    ag.log(f"hashing {path} ({ag.gib(real.stat().st_size)})")
    h = hashlib.sha256()
    with open(real, "rb") as f:
        for chunk in iter(lambda: f.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()


def hf_blob_digest(path):
    """The sha256 a Hugging Face cache names path's contents by: the
    name of the blob, models--<owner>--<repo>/blobs/<sha256>, its link
    leads to first. That blob may itself link on, to a store of files
    named otherwise; the name in the repository is the digest. None
    for a path that leads to no such blob."""
    p = path.absolute()
    for _ in range(40):
        if (p.parent.name == "blobs" and p.parent.parent.name.startswith("models--")
                and SHA256_RE.fullmatch(p.name)):
            return p.name
        if not p.is_symlink():
            return None
        p = Path(os.path.normpath(p.parent / os.readlink(p)))
    return None


def hf_repos():
    """(repo id, snapshot) for each repository in the Hugging Face
    cache with a snapshot refs/main names."""
    cache = ag.hf_cache()
    try:
        dirs = sorted(p for p in cache.iterdir() if p.name.startswith("models--") and p.is_dir())
    except OSError:
        return []
    out = []
    for d in dirs:
        owner, sep, repo = d.name[len("models--"):].partition("--")
        if not sep:
            continue
        snap = ag.hf_snapshot(f"{owner}/{repo}")
        if snap is not None:
            out.append((f"{owner}/{repo}", snap))
    return out


def borrowed_models():
    """Every GGUF in the Hugging Face cache, by the name llama-server
    lists it under, <owner>/<repo>:<QUANT>: {name: entry path in the
    snapshot}. The first file of a name wins, as in llama.cpp."""
    out = {}
    for repo, snap in hf_repos():
        owner, _, model = repo.partition("/")
        for f in sorted(snap.rglob("*.gguf")):
            prefix = f.relative_to(snap).as_posix()[:-len(".gguf")]
            index = 1
            sm = LLAMA_SPLIT_RE.match(prefix)
            if sm:
                prefix, index = sm.group(1), int(sm.group(2))
            tm = LLAMA_TAG_RE.search(prefix)
            if index != 1 or not tm or any(s in prefix for s in SIDECARS):
                continue
            tag = tm.group(1).upper()
            name = f"{repo}:{tag}"
            if name in out:
                continue
            if not (NAMESPACE_RE.fullmatch(owner) and NAME_PART_RE.fullmatch(model)
                    and NAME_PART_RE.fullmatch(tag)):
                ag.log(f"warning: {name} in the Hugging Face cache is not a name Ollama takes; skipped")
                continue
            out[name] = f
    return out


def plan_entry(entry, declared, ctx):
    files = {}
    for f in model_files(entry):
        files[f.name] = digest(f, declared)
    return {"files": files, "contextLength": ctx, "path": str(entry)}


def prepare(state, models, host, server_args):
    """state/ollama: Ollama's store, its blobs links to the weights,
    named by digest. state/plan.json: what is to be created in it.
    state/home: the HOME Ollama runs with."""
    store = state / "ollama"
    blobs = store / "blobs"
    blobs.mkdir(parents=True, exist_ok=True)
    (state / "home").mkdir(exist_ok=True)
    plan = {}
    for mid, m in models.items():
        plan[mid] = plan_entry(m["entry"], m["sha256"], m["contextLength"])
    for name, entry in borrowed_models().items():
        try:
            plan[name] = plan_entry(entry, None, None)
        except OSError as e:
            ag.log(f"warning: {name}: cannot read {entry}: {e}; skipped")
    for name, p in plan.items():
        for fname, sha in p["files"].items():
            link = blobs / f"sha256-{sha}"
            if not link.exists() and not link.is_symlink():
                src = next(f for f in model_files(Path(p["path"])) if f.name == fname)
                link.symlink_to(src.resolve())
    tmp = state / "plan.json.new"
    tmp.write_text(json.dumps(plan), encoding="utf-8")
    tmp.replace(state / "plan.json")


def command(state, host, port, server_args):
    env = dict(os.environ)
    h = f"[{host}]" if ":" in host else host
    env.update({
        "OLLAMA_HOST": f"{h}:{port}",
        "OLLAMA_MODELS": str(state / "ollama"),
        "HOME": str(state / "home"),
        # The links are made before Ollama starts, when no manifest
        # names them yet; pruning would remove them.
        "OLLAMA_NOPRUNE": "1",
        # Local models only, and no sign-in to the user's account.
        "OLLAMA_NO_CLOUD": "1",
    })
    return [OLLAMA, "serve"] + server_args, env


def api(base, method, path, body=None):
    data = json.dumps(body).encode() if body is not None else None
    req = urllib.request.Request(f"{base}{path}", data=data, method=method,
                                 headers={"content-type": "application/json"})
    try:
        with urllib.request.urlopen(req, timeout=API_TIMEOUT) as r:
            raw = r.read()
    except urllib.error.HTTPError as e:
        try:
            msg = json.loads(e.read()).get("error")
        except (OSError, ValueError, AttributeError):
            msg = None
        raise ValueError(f"{method} {path}: HTTP {e.code}{': ' + msg if msg else ''}") from None
    return json.loads(raw) if raw.strip() else {}


# GGUF value types (ggml's gguf.h) and the sizes of the fixed ones.
GGUF_SIZES = {0: 1, 1: 1, 2: 2, 3: 2, 4: 4, 5: 4, 6: 4, 7: 1, 10: 8, 11: 8, 12: 8}
GGUF_STRING, GGUF_ARRAY = 8, 9


def gguf_header_end(path):
    """Where a GGUF's header (key-values and tensor infos) ends: the
    part of the file Ollama reads to create a model from it."""
    import struct
    with open(path, "rb") as f:
        def u(fmt):
            n = struct.calcsize(fmt)
            b = f.read(n)
            if len(b) != n:
                raise ValueError(f"{path} ends inside its GGUF header")
            return struct.unpack("<" + fmt, b)[0]

        def skip_string():
            f.seek(u("Q"), 1)

        def skip_value(t):
            if t == GGUF_STRING:
                skip_string()
            elif t == GGUF_ARRAY:
                at, n = u("I"), u("Q")
                if at in GGUF_SIZES:
                    f.seek(GGUF_SIZES[at] * n, 1)
                else:
                    for _ in range(n):
                        skip_value(at)
            elif t in GGUF_SIZES:
                f.seek(GGUF_SIZES[t], 1)
            else:
                raise ValueError(f"{path}: unknown GGUF value type {t}")

        if f.read(4) != b"GGUF":
            raise ValueError(f"{path} is not a GGUF file")
        u("I")
        tensors, kvs = u("Q"), u("Q")
        for _ in range(kvs):
            skip_string()
            skip_value(u("I"))
        for _ in range(tensors):
            skip_string()
            f.seek(8 * u("I"), 1)
            f.seek(4 + 8, 1)
        return f.tell()


def standing_in(blobs, digests):
    """Swaps each blob link for a file of the gateway's own: the GGUF's
    header, then a hole to its full size. Ollama's create reads no more
    than the header, and sets the blob's times, which it cannot do on a
    file in the Nix store and should not do to the user's Hugging Face
    cache. Returns a function that puts the links back."""
    swapped = []
    for d in sorted(set(digests)):
        link = blobs / f"sha256-{d}"
        if not link.is_symlink():
            continue
        target = Path(os.readlink(link))
        tmp = blobs / f".stand-in-{d}"
        with open(target, "rb") as src, open(tmp, "wb") as dst:
            dst.write(src.read(gguf_header_end(target)))
            dst.truncate(target.stat().st_size)
        tmp.replace(link)
        swapped.append((link, target))

    def restore():
        for link, target in swapped:
            tmp = link.with_name(f".link-{link.name}")
            if tmp.is_symlink() or tmp.exists():
                tmp.unlink()
            tmp.symlink_to(target)
            tmp.replace(link)
    return restore


def manifest_digests(store):
    """The sha256 of every blob a manifest in Ollama's store names:
    the blobs a model it serves may load at any moment. Ollama keeps a
    model's manifest under manifests-v2/<host>/<namespace>/<model>/<tag>,
    a link to the manifest's own blob (manifests/ before 0.40); a
    manifest list names its manifests by digest, as blobs."""
    out = set()

    def read(f, depth=0):
        try:
            mf = json.loads(f.read_text(encoding="utf-8"))
        except (OSError, ValueError):
            return
        if not isinstance(mf, dict):
            return
        for layer in [mf.get("config")] + list(mf.get("layers") or []) + list(mf.get("manifests") or []):
            d = layer.get("digest") if isinstance(layer, dict) else None
            if isinstance(d, str) and d.startswith("sha256:"):
                out.add(d[len("sha256:"):])
                if depth == 0 and layer in (mf.get("manifests") or []):
                    read(store / "blobs" / f"sha256-{d[len('sha256:'):]}", 1)

    for root in sorted(store.glob("manifests*")):
        for f in root.rglob("*"):
            if f.is_file():
                read(f)
    return out


def create(base, blobs, name, p, served=None):
    """Creates name in Ollama from the plan entry p.

    served: {name: plan entry} of the models Ollama serves, once it
    may be asked to load them (after ready); None before. A blob one
    of their manifests names is never swapped for a stand-in, which
    such a load would read. Ollama cannot create a model from it as it
    is either: it sets the blob's times, and the blob links to a file
    it may not write. So a model whose weights are a served model's is
    a copy of a served model with the same blobs and settings, and
    with none, it is not created until a restart."""
    if served is not None and manifest_digests(blobs.parent) & set(p["files"].values()):
        # The same blobs, whatever the files are called where they are.
        twin = next((n for n, q in served.items() if n != name
                     and sorted(q["files"].values()) == sorted(p["files"].values())
                     and q["contextLength"] == p["contextLength"]), None)
        if twin is None:
            raise ValueError("its weights are those of a model Ollama serves, under other settings, and "
                             "Ollama cannot create it without reading a stand-in for them where that model "
                             "loads them from; restart the gateway to serve it")
        api(base, "POST", "/api/copy", {"source": twin, "destination": name})
        return
    req = {"model": name, "files": {f: f"sha256:{d}" for f, d in p["files"].items()}, "stream": False}
    if p["contextLength"]:
        req["parameters"] = {"num_ctx": p["contextLength"]}
    restore = standing_in(blobs, p["files"].values())
    try:
        api(base, "POST", "/api/create", req)
    finally:
        restore()


def apply(base, state, serving):
    """Creates every model the plan names that the last apply did not
    create as it is now, and deletes the ones it created that the plan
    no longer names. A model Ollama refuses is a warning; it is not
    served. serving: Ollama may be asked to load the models already
    created (a reload, after ready)."""
    plan = json.loads((state / "plan.json").read_text(encoding="utf-8"))
    applied_file = state / "applied.json"
    applied = json.loads(applied_file.read_text()) if applied_file.exists() else {}
    blobs = state / "ollama" / "blobs"
    done = {}
    for name, p in plan.items():
        if applied.get(name) == p:
            done[name] = p
            continue
        try:
            create(base, blobs, name, p, {**applied, **done} if serving else None)
            done[name] = p
        except (OSError, ValueError) as e:
            ag.log(f"warning: {name}: Ollama would not create it: {e}")
    for name in sorted(set(applied) - set(plan)):
        try:
            api(base, "DELETE", "/api/delete", {"model": name})
        except ValueError as e:
            ag.log(f"warning: {name}: Ollama would not delete it: {e}")
    applied_file.write_text(json.dumps(done))


def started(base, state, server_args):
    # Before ready: no caller has been told the models are there.
    apply(base, state, serving=False)


def reload(base, state, server_args):
    apply(base, state, serving=True)


def num_ctx(parameters):
    """num_ctx in /api/show's parameters, a Modelfile's PARAMETER lines."""
    for line in (parameters or "").splitlines():
        k, _, v = line.strip().partition(" ")
        if k == "num_ctx" and v.strip().isdigit():
            return int(v.strip())
    return None


def status(base):
    listed = ag.get_json(f"{base}/api/tags").get("models", [])
    loaded = {m["name"]: m for m in ag.get_json(f"{base}/api/ps").get("models", [])}
    borrowed = None
    out = []
    for e in listed:
        name = e["name"]
        m = {"id": name, "loaded": name in loaded, "contextLength": None}
        if name in loaded:
            # The window it runs with.
            m["contextLength"] = loaded[name].get("context_length") or None
        else:
            # The window it was created with. With none, Ollama picks
            # one when it loads the model, by the memory it finds, so
            # none is said.
            try:
                req = urllib.request.Request(f"{base}/api/show", data=json.dumps({"model": name}).encode(),
                                             headers={"content-type": "application/json"})
                with urllib.request.urlopen(req, timeout=10) as r:
                    m["contextLength"] = num_ctx(json.load(r).get("parameters"))
            except (OSError, ValueError):
                pass
        # A model borrowed from the Hugging Face cache: the file there.
        if "/" in name and ":" in name:
            if borrowed is None:
                borrowed = borrowed_models()
            if name in borrowed:
                m["path"] = str(borrowed[name])
        out.append(m)
    return out


if __name__ == "__main__":
    ag.main(sys.modules[__name__])
