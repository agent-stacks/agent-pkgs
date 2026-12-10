"""agent-gateway-llama-cpp: llama.cpp's llama-server behind the
agent-gateway contract (agent-stacks spec proposal 0002, section 7).

The contract itself is agent_gateway.py, shared with the other
agent-gateway-* packages; this is what is particular to llama-server.
"""

import glob
import json
import os
import re
import shutil
import subprocess
import sys
import urllib.parse
import urllib.request
from pathlib import Path

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import agent_gateway as ag  # noqa: E402
from agent_gateway import Skip  # noqa: E402

# Filled in by the package build.
LLAMA_SERVER = "@llamaServer@"
VERSION = "@version@"
PLATFORMS = json.loads("""@platforms@""")
# The GPU backends llama-server is built with: ["metal"] on macOS,
# ["cuda"] for the CUDA build, [] for the CPU-only one.
ACCELERATION = json.loads("""@acceleration@""")

NAME = "agent-gateway-llama-cpp"
SERVER = "llama-server"
FORMATS = json.loads("""@formats@""")  # filled in, from passthru.agentGateway
# What llama-server serves itself, at these paths under /v1.
PROTOCOLS = ["anthropic-messages", "openai-chat-completions", "open-responses"]
DEFAULT_PORT = 9931
DESCRIBE_EXTRA = {"acceleration": ACCELERATION}
HEALTH_PATH = "/health"
# The layouts whose entry can be handed to llama-server as one file.
LAYOUTS = ["plain", "hf-cache"]
SPLIT_RE = re.compile(r"-(\d{5})-of-(\d{5})\.gguf$")
# The ID is a preset section name, "[<id>]": llama.cpp's ini reader ends
# it at ']', trims no inner blanks, and keeps '*' and 'default' for its
# own sections. The links are named apart from the ID, so a file name
# puts no limit on it.
PRESET_RESERVED = ("*", "default")


def id_problem(mid):
    if "]" in mid or mid != mid.strip(" \t") or mid in PRESET_RESERVED:
        return "cannot name a llama-server preset section (']', blanks at either end, '*' or 'default')"
    return None


def hf_cache():
    """llama.cpp reads LLAMA_CACHE before the Hugging Face variables."""
    if os.environ.get("LLAMA_CACHE"):
        return Path(os.environ["LLAMA_CACHE"]).expanduser()
    return ag.hf_cache()


def check_files(d, m, mid):
    ag.check_format_and_platform(m)
    layout = m.get("layout", "plain")
    if layout not in LAYOUTS:
        raise Skip("layout", f"layout {layout!r} cannot be handed to llama-server ({', '.join(LAYOUTS)})")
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
    ag.check_memory(weights, ag.metal_memory_limit(metal_working_set))
    return {"id": mid, "entry": ep}


# llama-server --list-devices names Metal's device with what ggml-metal
# reports as its memory: the recommended working set.
METAL_DEVICE_RE = re.compile(r"^\s*(?:MTL\d*|Metal): .*\((\d+) MiB, \d+ MiB free\)", re.M)


def metal_working_set():
    """Metal's recommended working set in bytes, as llama-server's
    Metal backend reports it; 0 when it names no Metal device."""
    try:
        r = subprocess.run([LLAMA_SERVER, "--list-devices"], capture_output=True, text=True, timeout=60)
    except (OSError, subprocess.TimeoutExpired):
        return 0
    m = METAL_DEVICE_RE.search(r.stdout) if r.returncode == 0 else None
    return int(m.group(1)) * 2**20 if m else 0


def prepare(state, models, host, server_args):
    """Links to every entry under state/models, and the preset naming
    them by ID. Links only: llama-server reads through them. Each model's
    links are in a directory of their own, numbered, under names of the
    gateway's choosing, so that neither the ID nor the model's file names
    reach a path the preset holds."""
    links = state / "models"
    if links.exists():
        shutil.rmtree(links)
    links.mkdir()
    ini = ["version = 1", ""]
    for n, (mid, m) in enumerate(models.items(), 1):
        entry = m["entry"]
        sub = links / f"{n:04d}"
        sub.mkdir()
        sm = SPLIT_RE.search(entry.name)
        if sm:
            # llama.cpp finds the other shards by the first one's name.
            stem = entry.name[:sm.start()]
            for f in sorted(entry.parent.glob(f"{glob.escape(stem)}-*-of-{sm.group(2)}.gguf")):
                (sub / f"model{SPLIT_RE.search(f.name).group(0)}").symlink_to(f.absolute())
            model = sub / f"model-00001-of-{sm.group(2)}.gguf"
        else:
            model = sub / "model.gguf"
            model.symlink_to(entry.absolute())
        ini += [f"[{mid}]", f"model = {model}"]
        mmproj = sorted(entry.parent.glob("mmproj*.gguf"))
        if mmproj:
            (sub / "mmproj.gguf").symlink_to(mmproj[0].absolute())
            ini.append(f"mmproj = {sub / 'mmproj.gguf'}")
        ini.append("")
    tmp = state / "models.ini.new"
    tmp.write_text("\n".join(ini), encoding="utf-8")
    tmp.replace(state / "models.ini")


def cors_args(server_args):
    """No browser origin may call the model: llama-server allows every
    origin by default, and echoes it back with credentials, so any web
    page could. Its "localhost" value refuses a cross-origin request
    and still lets its own web UI in. Agents send no Origin and need no
    CORS. A user who wants a browser client names the origins with
    `-- --cors-origins <origins>` or LLAMA_ARG_CORS_ORIGINS, which this
    then leaves alone."""
    named = any(a == "--cors-origins" or a.startswith("--cors-origins=") for a in server_args)
    if named or os.environ.get("LLAMA_ARG_CORS_ORIGINS"):
        return []
    return ["--cors-origins", "localhost"]


def command(state, host, port, server_args):
    # Router mode over the preset: every model at one endpoint.
    # --offline: the router hands its arguments to every model it loads,
    # and without it a borrowed model ("-hf <repo>:<quant>") asks the Hub
    # for the repository's files on each load, and fetches a newer
    # revision when there is one. Models come from the stack or from the
    # user's own `hf download`; serve never downloads one. A file the
    # cache does not hold fails the load instead.
    return [LLAMA_SERVER, "--models-preset", str(state / "models.ini"),
            "--host", host, "--port", str(port), "--offline"] + cors_args(server_args) + server_args, None


def reload(base, state, server_args):
    urllib.request.urlopen(f"{base}/v1/models?reload=1", timeout=30).read()


def cached_file(mid):
    """The GGUF in the Hugging Face cache llama-server lists as mid,
    "<owner>/<repo>:<QUANT>": the snapshot's file whose name ends in the
    quantisation, its first shard when split. None when the cache this
    process sees does not hold it."""
    repo, _, quant = mid.rpartition(":")
    snap = ag.hf_snapshot(repo) if repo and quant else None
    if snap is None:
        return None
    for f in sorted(snap.glob("*.gguf")):
        sm = SPLIT_RE.search(f.name)
        if sm and sm.group(1) != "00001":
            continue
        stem = f.name[:sm.start()] if sm else f.name[:-len(".gguf")]
        if not f.name.startswith("mmproj") and stem.upper().endswith(quant.upper()):
            return str(f)
    return None


def status(base):
    out = []
    for e in ag.get_json(f"{base}/v1/models").get("data", []):
        st = (e.get("status") or {}).get("value")
        # A server started on one model (not a router) reports no status.
        loaded = st == "loaded" if st else True
        ctx = path = None
        if loaded:
            q = f"?model={urllib.parse.quote(e['id'], safe='')}" if st else ""
            try:
                props = ag.get_json(f"{base}/props{q}")
                ctx = (props.get("default_generation_settings") or {}).get("n_ctx") or props.get("n_ctx")
                path = props.get("model_path")
            except (OSError, ValueError):
                pass
        if ctx is None:
            ctx = e.get("context_length") or (e.get("meta") or {}).get("n_ctx_train")
        m = {"id": e["id"], "loaded": loaded, "contextLength": ctx}
        # A router lists what it found in the Hugging Face cache as
        # "cache", and a carried model, from the preset, as "preset".
        # Asking an unloaded model for its path would load it, so its
        # file is looked up in the cache.
        if e.get("source") == "cache":
            path = ag.in_hf_snapshot(path) or cached_file(e["id"])
            if path:
                m["path"] = path
        out.append(m)
    return out


if __name__ == "__main__":
    ag.main(sys.modules[__name__])
