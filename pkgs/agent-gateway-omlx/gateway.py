"""agent-gateway-omlx: oMLX behind the agent-gateway contract
(agent-stacks spec proposal 0002, section 7).

The contract itself is agent_gateway.py, shared with the other
agent-gateway-* packages; this is what is particular to oMLX.
"""

import json
import os
import shutil
import subprocess
import sys
import urllib.request
from pathlib import Path

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import agent_gateway as ag  # noqa: E402
from agent_gateway import Skip  # noqa: E402

# Filled in by the package build.
OMLX = "@omlx@"
MLX_PYTHON = "@mlxPython@"
VERSION = "@version@"
PLATFORMS = json.loads("""@platforms@""")

NAME = "agent-gateway-omlx"
SERVER = "oMLX"
# oMLX's GGUF support is a separate engine (Splash) that is not packaged.
FORMATS = json.loads("""@formats@""")  # filled in, from passthru.agentGateway
# What oMLX serves itself, at these paths under /v1.
PROTOCOLS = ["anthropic-messages", "openai-chat-completions", "open-responses"]
DEFAULT_PORT = 8000
# MLX >= 0.29.2 needs macOS 15 (oMLX's README and packaging notes).
MINIMUM_MACOS = "15.0"
DESCRIBE_EXTRA = {"minimumMacOS": MINIMUM_MACOS}
# 503 while pinned models preload, 200 once requests are served.
HEALTH_PATH = "/health"
# The layouts whose entry is a model directory oMLX can be pointed at.
LAYOUTS = ["plain", "hf-cache"]


def id_problem(mid):
    """oMLX names a model by its directory, the ID's link: it passes over
    a name starting with '.', and a name is one file name long."""
    if mid.startswith("."):
        return "starts with '.', which oMLX skips as a hidden directory"
    if len(mid.encode()) > 255:
        return "is longer than a file name can be (255 bytes)"
    return None


def macos_version():
    if os.environ.get("AGENT_GATEWAY_MACOS_VERSION"):
        return os.environ["AGENT_GATEWAY_MACOS_VERSION"]
    import platform
    return platform.mac_ver()[0] or None


def version_tuple(v):
    return tuple(int(p) for p in v.split(".") if p.isdigit())


def metal_working_set():
    """Metal's recommended working set in bytes, asked of oMLX's own
    MLX; 0 when MLX cannot answer."""
    probe = ("import mlx.core as mx\n"
             "info = mx.device_info() if hasattr(mx, 'device_info') else mx.metal.device_info()\n"
             "print(info['max_recommended_working_set_size'])")
    try:
        r = subprocess.run([MLX_PYTHON, "-I", "-c", probe], capture_output=True, text=True, timeout=60)
        return int(r.stdout.strip()) if r.returncode == 0 else 0
    except (OSError, ValueError, subprocess.TimeoutExpired):
        return 0


def check_files(d, m, mid):
    ag.check_format_and_platform(m)
    mv = macos_version()
    if mv and version_tuple(mv) < version_tuple(MINIMUM_MACOS):
        raise Skip("host", f"oMLX needs macOS {MINIMUM_MACOS} or later, this is {mv}")
    layout = m.get("layout", "plain")
    if layout not in LAYOUTS:
        raise Skip("layout", f"layout {layout!r} cannot be handed to oMLX ({', '.join(LAYOUTS)})")
    entry = ag.check_entry(m)
    ep = d / entry
    if not ep.exists():  # follows every link, so a dangling one is caught
        raise Skip("weights", f"entry {entry} is missing")
    if not ep.is_dir():
        raise Skip("weights", f"entry {entry} is not an MLX model directory")
    try:
        cfg = json.loads((ep / "config.json").read_text())
    except FileNotFoundError:
        raise Skip("weights", f"entry {entry} has no config.json")
    except (OSError, ValueError) as e:
        raise Skip("weights", f"cannot read {entry}config.json: {e}")
    tensors = sorted(p for p in ep.glob("*.safetensors") if p.is_file())
    if not tensors:
        raise Skip("weights", f"entry {entry} has no .safetensors weights")
    index = ep / "model.safetensors.index.json"
    if index.is_file():
        try:
            shards = set((json.loads(index.read_text()).get("weight_map") or {}).values())
        except (OSError, ValueError) as e:
            raise Skip("weights", f"cannot read {index.name}: {e}")
        missing = sorted(s for s in shards if not (ep / s).is_file())
        if missing:
            raise Skip("weights", f"{len(missing)} shard(s) the index names are missing, e.g. {missing[0]}")
    weights = ag.check_listed_files(ep, m)
    if weights is None:
        weights = sum(p.stat().st_size for p in tensors)
    check_quantization(m, cfg)
    ag.check_memory(weights, ag.metal_memory_limit(metal_working_set))
    return {"id": mid, "entry": ep}


def check_quantization(m, cfg):
    """model.json's config.quantization against config.json's. Whether
    MLX loads that quantization only shows when it loads the model."""
    declared = (m.get("config") or {}).get("quantization")
    if not isinstance(declared, dict) or "bits" not in declared:
        return
    actual = cfg.get("quantization") or cfg.get("quantization_config")
    if not isinstance(actual, dict):
        raise Skip("weights", f"model.json says {declared['bits']}-bit, config.json is not quantized")
    for ours, theirs in (("bits", "bits"), ("groupSize", "group_size")):
        if ours in declared and declared[ours] != actual.get(theirs):
            raise Skip("weights", f"model.json says {ours} {declared[ours]}, config.json says {actual.get(theirs)}")


def api_key(server_args):
    """The key oMLX was given, to call its admin API with."""
    for i, a in enumerate(server_args):
        if a == "--api-key" and i + 1 < len(server_args):
            return server_args[i + 1]
        if a.startswith("--api-key="):
            return a.split("=", 1)[1]
    return os.environ.get("OMLX_API_KEY") or None


# The paged SSD cache (oMLX's KV prefix cache) is capped at the smaller
# of these. oMLX's own default, "auto", is half the free disk: hundreds
# of GB on a laptop. A prompt the size of an agent's, 10-30k tokens, is
# 1-5 GB of KV for a 7-8B model, so 16 GB keeps a few of them.
SSD_CACHE_MAX = 16 * 2**30
SSD_CACHE_FREE_FRACTION = 0.1


def user_cache():
    """$XDG_CACHE_HOME, else ~/.cache, of the user running the gateway
    (oMLX itself runs with another HOME)."""
    return Path(os.environ.get("XDG_CACHE_HOME") or Path.home() / ".cache")


def ssd_cache_dir():
    """Where oMLX keeps its paged SSD cache: per user, so that it
    survives a restart and a prompt seen before is not prefilled again."""
    return user_cache() / NAME / "ssd-cache"


def ssd_cache_max(d):
    """The SSD cache's cap: SSD_CACHE_MAX, or a tenth of the free space
    where it lives when that is less."""
    p = d
    while not p.exists() and p.parent != p:
        p = p.parent
    try:
        free = shutil.disk_usage(p).free
    except OSError:
        free = SSD_CACHE_MAX
    return f"{max(min(SSD_CACHE_MAX, int(free * SSD_CACHE_FREE_FRACTION)) // 2**20, 1)}MB"


def cors_origins():
    """The browser origins oMLX allows: none, unless
    AGENT_GATEWAY_OMLX_CORS_ORIGINS names some (comma-separated). oMLX
    allows every origin by default, so any web page could call the
    model; agents send no Origin and need no CORS. oMLX reads its CORS
    origins from settings.json alone, with no flag or variable."""
    v = os.environ.get("AGENT_GATEWAY_OMLX_CORS_ORIGINS", "")
    return [o.strip() for o in v.split(",") if o.strip()]


def hf_snapshot_of(repo):
    """The snapshot of a Hugging Face cache repository directory oMLX
    would load: the one refs/main (or refs/master) names, else the
    newest. None when there is none."""
    for ref in ("main", "master"):
        try:
            snap = repo / "snapshots" / (repo / "refs" / ref).read_text().strip()
        except (OSError, ValueError):
            continue
        if snap.is_dir():
            return snap
    try:
        snaps = [p for p in (repo / "snapshots").iterdir() if p.is_dir()]
    except OSError:
        return None
    return max(snaps, key=lambda p: p.stat().st_mtime) if snaps else None


def is_gguf_snapshot(snap):
    """A snapshot oMLX would take for GGUF models, which it serves only
    through an engine that is not packaged: .gguf files at its top or
    one folder down, and no .safetensors at its top, as oMLX tells."""
    try:
        if any(snap.glob("*.safetensors")):
            return False
        return any(snap.glob("*.gguf")) or any(snap.glob("*/*.gguf"))
    except OSError:
        return False


def link_borrowed(borrowed):
    """borrowed: one link per repository in the Hugging Face cache oMLX
    may serve, named as in the cache, so that oMLX takes each for a
    cache entry and names it as it would. GGUF repositories are left
    out: oMLX would list them only in its admin pages, yet make one its
    default model, which a request naming no model then lands on."""
    if borrowed.exists():
        shutil.rmtree(borrowed)
    borrowed.mkdir()
    cache = ag.hf_cache()
    try:
        repos = sorted(p for p in cache.iterdir() if p.name.startswith("models--") and p.is_dir())
    except OSError:
        return
    for repo in repos:
        snap = hf_snapshot_of(repo)
        if snap is not None and not is_gguf_snapshot(snap):
            (borrowed / repo.name).symlink_to(repo.absolute(), target_is_directory=True)


def prepare(state, models, host, server_args):
    """state/models: one link per model, named by its ID, to its model
    directory; oMLX names a model by its directory. state/borrowed: the
    Hugging Face cache's MLX repositories, which oMLX is pointed at in
    place of scanning the cache itself. state/base: oMLX's base path.
    state/home: the HOME it runs with."""
    links = state / "models"
    if links.exists():
        shutil.rmtree(links)
    links.mkdir()
    for mid, m in models.items():
        (links / mid).symlink_to(m["entry"].absolute(), target_is_directory=True)
    link_borrowed(state / "borrowed")
    (state / "home").mkdir(exist_ok=True)
    base = state / "base"
    if not base.exists():
        base.mkdir()
        # Reloading is an admin call. On loopback without a key, let it
        # through without one, as oMLX's own setting does; with a key
        # (required off loopback) the gateway sends it.
        skip = ag.is_loopback(host) and not api_key(server_args)
        cache = ssd_cache_dir()
        # Read before oMLX's variables (OMLX_SSD_CACHE_DIR,
        # OMLX_SSD_CACHE_MAX_SIZE) and flags (--paged-ssd-cache-dir,
        # --paged-ssd-cache-max-size, --no-cache), which beat it.
        (base / "settings.json").write_text(json.dumps({
            "version": "1.0",
            "auth": {"skip_api_key_verification": skip},
            "server": {"cors_origins": cors_origins()},
            "huggingface": {"hf_cache_enabled": False},
            "cache": {"ssd_cache_dir": str(cache), "ssd_cache_max_size": ssd_cache_max(cache)},
        }))


def command(state, host, port, server_args):
    env = dict(os.environ)
    # The Hugging Face cache stays the user's, wherever HOME points:
    # oMLX looks in HF_HUB_CACHE, else HF_HOME/hub, else under HOME.
    if not env.get("HF_HUB_CACHE") and env.get("HUGGINGFACE_HUB_CACHE"):
        env["HF_HUB_CACHE"] = env["HUGGINGFACE_HUB_CACHE"]
    if not env.get("HF_HOME"):
        env["HF_HOME"] = str(user_cache() / "huggingface")
    env["HOME"] = str(state / "home")
    # The gateway decides these; oMLX would let them override it.
    for k in ("OMLX_BASE_PATH", "OMLX_MODEL_DIR", "OMLX_HOST", "OMLX_PORT", "OMLX_HF_CACHE_ENABLED"):
        env.pop(k, None)
    model_dirs = f"{state / 'models'},{state / 'borrowed'}"
    return [OMLX, "serve", "--model-dir", model_dirs, "--base-path", str(state / "base"),
            "--host", host, "--port", str(port)] + server_args, env


def auth_headers(key):
    return {"Authorization": f"Bearer {key}"} if key else {}


def reload(base, state, server_args):
    req = urllib.request.Request(f"{base}/admin/api/reload", data=b"", method="POST",
                                 headers=auth_headers(api_key(server_args)))
    with urllib.request.urlopen(req, timeout=120) as r:
        body = json.load(r)
    if body.get("success") is False:
        raise ValueError(body.get("message") or body)


def through_repo_link(path):
    """path with the gateway's link to a Hugging Face cache repository
    (state/borrowed/models--<owner>--<repo>) replaced by where it
    points, the repository in the cache."""
    if not path:
        return path
    p = Path(path)
    for i, part in enumerate(p.parts):
        if part.startswith("models--") and i and p.parts[i - 1] == "borrowed":
            repo = Path(*p.parts[:i + 1])
            if repo.is_symlink():
                return str(Path(os.readlink(repo)).joinpath(*p.parts[i + 1:]))
            break
    return path


def status(base):
    # status runs apart from serve and sees only its environment, so
    # the key reaches it as OMLX_API_KEY alone; a key passed to serve
    # as `-- --api-key` is not one status can send.
    h = auth_headers(os.environ.get("OMLX_API_KEY"))
    listed = ag.get_json(f"{base}/v1/models", h).get("data", [])
    detail = {s["id"]: s for s in ag.get_json(f"{base}/v1/models/status", h).get("models", [])}
    out = []
    for e in listed:
        s = detail.get(e["id"], {})
        out.append({
            "id": e["id"],
            "loaded": bool(s.get("loaded")),
            # The window oMLX enforces, loaded or not, which is the one a
            # loaded model runs with: a per-model or policy limit, else
            # what the model's config.json says.
            "contextLength": s.get("max_context_window") or s.get("model_context_length"),
        })
        # A borrowed model is loaded from its snapshot in the Hugging
        # Face cache, through the gateway's link to its repository; a
        # carried one from the gateway's link to it.
        path = ag.in_hf_snapshot(through_repo_link(s.get("model_path")))
        if path:
            out[-1]["path"] = path
    return out


if __name__ == "__main__":
    ag.main(sys.modules[__name__])
