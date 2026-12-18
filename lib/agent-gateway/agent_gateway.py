"""The agent-gateway contract (agent-stacks spec proposal 0002, section
7), shared by the agent-gateway-* packages.

  agent-gateway-<name> describe
  agent-gateway-<name> check <model dir | model.json>...
  agent-gateway-<name> serve [--listen <host:port>] [<models dir>...] [-- <server args>]
  agent-gateway-<name> status --url <url>

Results go to standard output, everything else (the server's log
included) to standard error. Standard library only.

Each package's gateway.py is a backend: what its server loads, how the
models are handed to it, the command that starts it, how it reloads,
and where it reports what it serves. Everything the contract fixes is
here, so that every gateway answers the same way. A backend is a
module with:

  NAME, SERVER, VERSION, PLATFORMS, FORMATS, PROTOCOLS, DEFAULT_PORT
  DESCRIBE_EXTRA          more describe fields ({} for none)
  LISTEN_ARGS             the server arguments that set where it
                          listens, which serve refuses after `--`
                          (optional; --host and --port by default)
  HEALTH_PATH             answers 200 once the server takes requests
  check_files(d, m, mid)  -> {"id": mid, ...}, or raise Skip
  id_problem(mid)         why the server cannot take an ID the spec
                          allows, or None (optional)
  hf_cache()              the Hugging Face cache its server borrows
                          models from, when it does not look where
                          the Hugging Face libraries do (optional)
  prepare(state, models, host, server_args)
                          writes what the server reads into state
  command(state, host, port, server_args) -> (argv, env or None)
  reload(base, state, server_args)
                          makes the running server re-read state
  started(base, state, server_args)
                          hands the server what it cannot read from
                          state before it starts, once it answers and
                          before serve says ready; raising stops it
                          (optional)
  status(base)            -> [{"id", "loaded", "contextLength"}], and
                          "path" for a borrowed model: where in the
                          Hugging Face cache the server finds it
"""

import json
import os
import re
import shutil
import signal
import socket
import subprocess
import sys
import tempfile
import time
import urllib.error
import urllib.request
from pathlib import Path

# What the spec keeps out of a model ID (proposal 0002, section 2).
ID_FORBIDDEN = "/:"
# The fields of a model with files; one with an endpoint has none of them.
FILE_FIELDS = ("layout", "format", "entry", "files")
READY_TIMEOUT = 120
# How long the server has to stop after SIGTERM before it is killed.
STOP_GRACE = 10
# Where nothing better is known, Metal wires about three quarters of
# unified memory by default, and a model bigger than that does not
# load or swaps.
MEMORY_FRACTION = 0.75

# The server arguments that set where a server listens, as
# llama-server, oMLX and LiteLLM spell them. serve passes its own, from
# --listen, and each takes the last one given: one after `--` would
# bind the server where serve did not check, and where its backend did
# not decide its rules for (LiteLLM's master key, say). A backend whose
# server spells them otherwise names them in LISTEN_ARGS. Ollama takes
# its address from OLLAMA_HOST alone, which its backend sets.
LISTEN_ARGS = ("--host", "--port")

B = None  # the backend, set by main()


def log(msg):
    print(f"{B.NAME}: {msg}", file=sys.stderr, flush=True)


def hf_cache():
    """The Hugging Face cache a server borrows models from, found as
    the Hugging Face libraries find it. A backend whose server looks
    elsewhere first says so with its own hf_cache()."""
    env = os.environ
    for var, sub in (("HF_HUB_CACHE", ()), ("HUGGINGFACE_HUB_CACHE", ()),
                     ("HF_HOME", ("hub",)), ("XDG_CACHE_HOME", ("huggingface", "hub"))):
        if env.get(var):
            return Path(env[var], *sub).expanduser()
    return Path.home() / ".cache" / "huggingface" / "hub"


def hf_snapshot(repo):
    """The snapshot of the Hugging Face repository repo ("<owner>/<repo>")
    in the cache the backend's server borrows from: the one refs/main
    names, as the Hugging Face libraries pick it. None when there is
    none."""
    cache = getattr(B, "hf_cache", hf_cache)()
    d = cache / f"models--{repo.replace('/', '--')}"
    try:
        snap = d / "snapshots" / (d / "refs" / "main").read_text().strip()
    except OSError:
        return None
    return snap if snap.is_dir() else None


def in_hf_snapshot(path):
    """path when it is in a Hugging Face cache snapshot,
    <cache>/models--<owner>--<repo>/snapshots/<revision>[/<file>], and
    None otherwise: a carried model's files are the gateway's own
    links, whatever they point at."""
    if not path:
        return None
    p = Path(path)
    for d in (p, p.parent):
        if d.parent.name == "snapshots" and d.parent.parent.name.startswith("models--"):
            return str(p)
    return None


def borrowed_from():
    """Where the server finds borrowed models, for the log."""
    cache = getattr(B, "hf_cache", hf_cache)()
    return f"the Hugging Face cache at {cache}{'' if cache.is_dir() else ' (no such directory)'}"


def host_platform():
    import platform
    if os.environ.get("AGENT_GATEWAY_PLATFORM"):
        return os.environ["AGENT_GATEWAY_PLATFORM"]
    arch = {"arm64": "aarch64"}.get(platform.machine(), platform.machine())
    return f"{arch}-{'darwin' if sys.platform == 'darwin' else 'linux'}"


def memory_override():
    """AGENT_GATEWAY_MEMORY_BYTES, for tests; None when unset."""
    v = os.environ.get("AGENT_GATEWAY_MEMORY_BYTES")
    return int(v) if v else None


def memory_override_problem():
    """Why AGENT_GATEWAY_MEMORY_BYTES is not a byte count, or None."""
    v = os.environ.get("AGENT_GATEWAY_MEMORY_BYTES")
    if v and not re.fullmatch(r"\d+", v.strip()):
        return f"AGENT_GATEWAY_MEMORY_BYTES is {v!r}, not a whole number of bytes"
    return None


def memory_fraction_limit():
    """Bytes of weights this host can load by the flat rule, or 0."""
    if memory_override() is not None:
        return memory_override()
    try:
        if sys.platform == "darwin":
            total = int(subprocess.check_output(["/usr/sbin/sysctl", "-n", "hw.memsize"]))
        else:
            total = os.sysconf("SC_PAGE_SIZE") * os.sysconf("SC_PHYS_PAGES")
    except (OSError, ValueError, subprocess.CalledProcessError):
        return 0
    return int(total * MEMORY_FRACTION)


_metal_limit = None


def metal_memory_limit(probe):
    """Bytes of weights this host can load: AGENT_GATEWAY_MEMORY_BYTES
    when set; on macOS, Metal's recommended working set
    (recommendedMaxWorkingSetSize), which probe() asks the backend's
    server for and returns as bytes, or 0 when it cannot tell; else,
    or when it cannot, the flat rule. Asked once per run."""
    global _metal_limit
    if _metal_limit is None:
        limit = memory_override()
        if limit is None and sys.platform == "darwin":
            limit = probe() or 0
        _metal_limit = limit or memory_fraction_limit()
    return _metal_limit


def gib(n):
    return f"{n / 2**30:.1f} GiB"


class Skip(Exception):
    def __init__(self, code, message):
        super().__init__(message)
        self.code = code
        self.message = message
        self.name = None


def check_listed_files(base, m):
    """Every file in model.json's files[] exists under base with its
    size. Returns the bytes of the weights files, or None when files[]
    names none."""
    weights = None
    for f in m.get("files") or []:
        fp = base / f["path"]
        if not fp.is_file():
            raise Skip("weights", f"{f.get('path')} is missing")
        size = fp.stat().st_size
        if "size" in f and size != f["size"]:
            raise Skip("weights", f"{f['path']} is {size} bytes, model.json says {f['size']}")
        if f.get("role") == "weights":
            weights = (weights or 0) + size
    return weights


def check_memory(weights, limit):
    if limit and weights > limit:
        raise Skip("memory", f"weights are {gib(weights)}, more than the {gib(limit)} this host can load")


def check_fields(m):
    """The model.json fields the gateway reads have the types the spec
    gives them, so that a wrong one is a model-json skip rather than a
    traceback."""
    if "endpoint" in m and not isinstance(m["endpoint"], dict):
        raise Skip("model-json", "endpoint is not an object")
    if "config" in m and not isinstance(m["config"], dict):
        raise Skip("model-json", "config is not an object")
    files = m.get("files")
    if files is None:
        return
    if not isinstance(files, list) or not all(isinstance(f, dict) for f in files):
        raise Skip("model-json", "files is not a list of objects")
    for f in files:
        if not isinstance(f.get("path"), str) or not f["path"]:
            raise Skip("model-json", f"a file's path is {f.get('path')!r}, not a non-empty string")
        if "size" in f and (not isinstance(f["size"], int) or isinstance(f["size"], bool)):
            raise Skip("model-json", f"{f['path']}'s size is {f['size']!r}, not a whole number")
        if "role" in f and not isinstance(f["role"], str):
            raise Skip("model-json", f"{f['path']}'s role is {f['role']!r}, not a string")


def check_format_and_platform(m):
    fmt = m.get("format")
    if fmt not in B.FORMATS:
        raise Skip("format", f"{B.SERVER} loads {', '.join(B.FORMATS)}, not {fmt!r}")
    plat = host_platform()
    if plat not in B.PLATFORMS:
        raise Skip("platform", f"{B.SERVER} is not built for {plat} ({', '.join(B.PLATFORMS)})")


def check_entry(m):
    """model.json's entry, or Skip model-json when it names none."""
    entry = m.get("entry")
    if not isinstance(entry, str) or not entry:
        raise Skip("model-json", "model.json names no entry")
    return entry


def check_model(arg):
    """One model directory (or its model.json) against this gateway.

    Returns what the backend's check_files returned, which holds the id,
    or raises Skip with the name check prints in .name: the model's id,
    or its directory's name when model.json cannot be read or its id is
    unusable."""
    p = Path(arg)
    d = p.parent if p.name == "model.json" else p
    try:
        return _check(d)
    except Skip as e:
        e.name = e.name or d.name
        raise


def id_problem(mid):
    """Why mid cannot be a model ID here, or None."""
    if not isinstance(mid, str) or not mid:
        return "is not a non-empty string"
    if any(c in mid for c in ID_FORBIDDEN):
        return "contains '/' or ':'"
    if any(ord(c) < 0x20 or ord(c) == 0x7F for c in mid):
        return "contains a control character"
    return getattr(B, "id_problem", lambda _: None)(mid)


def _check(d):
    mj = d / "model.json"
    if not mj.is_file():
        if (d / "endpoint.json").is_file():
            raise Skip("endpoint", "the model has an endpoint (endpoint.json); launch talks to it directly")
        raise Skip("model-json", f"no model.json in {d}")
    try:
        m = json.loads(mj.read_text(encoding="utf-8"))
    except (OSError, ValueError) as e:
        raise Skip("model-json", f"cannot read {mj}: {e}")
    if not isinstance(m, dict):
        raise Skip("model-json", f"{mj} is not a JSON object")
    # A model.json with no id is named by its directory.
    mid = m.get("id", d.name)
    problem = id_problem(mid)
    if problem:
        raise Skip("model-json", f"id {mid!r} {problem}")
    try:
        check_fields(m)
        if "endpoint" in m:
            both = [k for k in FILE_FIELDS if k in m]
            if both:
                raise Skip("model-json", f"model.json has both an endpoint and {', '.join(both)}")
            raise Skip("endpoint", f"the model has an endpoint ({m['endpoint'].get('url')}); launch talks to it directly")
        return B.check_files(d, m, mid)
    except Skip as e:
        e.name = mid
        raise


def cmd_describe(args):
    if args:
        die_usage("describe takes no arguments")
    print(json.dumps({
        "formats": B.FORMATS,
        "platforms": B.PLATFORMS,
        "version": B.VERSION,
        "protocols": B.PROTOCOLS,
        "defaultPort": B.DEFAULT_PORT,
        **B.DESCRIBE_EXTRA,
    }, indent=2))


def cmd_check(args):
    if not args:
        die_usage("check needs a model directory or model.json")
    # A skip is an answer, not a failure: exit 0 once every model has a
    # line. Only a check that cannot run at all exits non-zero.
    for a in args:
        try:
            model = check_model(a)
            print(f"{model['id']} ok", flush=True)
        except Skip as e:
            print(f"{e.name} skip {e.code} {e.message}", flush=True)


def scan(dirs, derived=False):
    """Every model in the models dirs this gateway can serve, by ID.

    derived: the dirs were not named but derived from FLOX_ENV, the
    convention for a stack's carried models. Any Flox environment is
    one, a stack or not, so one with no such folder carries no models,
    and that is said quietly. A dir named on the command line or in
    AGENT_STACKS_MODELS_DIR that is missing is a warning."""
    kept = {}
    for md in dirs:
        md = Path(md)
        if not md.exists() and derived:
            log(f"no carried models ({md} does not exist)")
            continue
        if not md.is_dir():
            log(f"warning: no models directory at {md}")
            continue
        for d in sorted(md.iterdir()):
            if not d.is_dir():
                continue
            try:
                model = check_model(d)
            except Skip as e:
                log(f"warning: {e.name} skip {e.code} {e.message}")
                continue
            if model["id"] in kept:
                log(f"warning: {model['id']} in {d} is already served from {kept[model['id']]['dir']}; skipped")
                continue
            model["dir"] = d
            kept[model["id"]] = model
    return kept


def parse_listen(s):
    m = re.match(r"^\[([^\]]+)\]:(\d+)$", s) or re.match(r"^([^:]*):(\d+)$", s)
    if not m or not 0 < int(m.group(2)) < 65536:
        raise ValueError(f"--listen takes <host>:<port>, got {s!r}")
    return m.group(1) or "127.0.0.1", int(m.group(2))


def moves_listen(arg):
    """Whether the server argument arg sets where the server listens:
    one of its LISTEN_ARGS, with its value apart or after '=', or
    shortened, as argparse (oMLX's parser) takes a long option. '_' is
    '-', as llama-server reads it."""
    stem = arg.split("=", 1)[0].replace("_", "-")
    return (len(stem) > 2 and stem.startswith("--")
            and any(a.startswith(stem) for a in getattr(B, "LISTEN_ARGS", LISTEN_ARGS)))


def is_loopback(host):
    return host in ("localhost", "::1") or host.startswith("127.")


def emit_error(code, msg):
    print(f"error {code} {msg}", flush=True)
    sys.exit(1)


def cmd_serve(args):
    listen = f"127.0.0.1:{B.DEFAULT_PORT}"
    dirs, server_args = [], []
    i = 0
    while i < len(args):
        a = args[i]
        if a == "--":
            server_args = args[i + 1:]
            break
        if a == "--listen":
            if i + 1 >= len(args):
                die_usage("--listen needs <host>:<port>")
            listen = args[i + 1]
            i += 2
            continue
        if a.startswith("--listen="):
            listen = a.split("=", 1)[1]
        elif a.startswith("-"):
            die_usage(f"unexpected {a!r}; server arguments go after --")
        else:
            dirs.append(a)
        i += 1
    derived = False
    if not dirs:
        if os.environ.get("AGENT_STACKS_MODELS_DIR"):
            dirs = [p for p in os.environ["AGENT_STACKS_MODELS_DIR"].split(":") if p]
        elif os.environ.get("FLOX_ENV"):
            dirs = [str(Path(os.environ["FLOX_ENV"]) / "share" / "agent-models")]
            derived = True

    try:
        host, port = parse_listen(listen)
    except ValueError as e:
        emit_error("address", str(e))
    moved = [a for a in server_args if moves_listen(a)]
    if moved:
        emit_error("address", f"{moved[0]!r} after -- would move {B.SERVER} off the address serve "
                   f"listens on; choose the address with --listen <host>:<port>")
    try:
        info = socket.getaddrinfo(host, port, type=socket.SOCK_STREAM)[0]
        with socket.socket(info[0], socket.SOCK_STREAM) as s:
            s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
            s.bind(info[4])
            s.listen()
    except OSError as e:
        emit_error("address", f"cannot listen on {listen}: {e.strerror or e}")

    state = Path(tempfile.mkdtemp(prefix=f"{B.NAME}."))
    try:
        serve(state, dirs, host, port, server_args, derived)
    finally:
        shutil.rmtree(state, ignore_errors=True)


def serve(state, dirs, host, port, server_args, derived=False):
    models = scan(dirs, derived)
    B.prepare(state, models, host, server_args)
    log(f"serving {len(models)} model(s) from {', '.join(dirs) or 'no models directory'}"
        f"{': ' + ', '.join(models) if models else ''}; borrowed models from {borrowed_from()} too")
    argv, env = B.command(state, host, port, server_args)
    # In this process group, so that a service manager or a terminal
    # stopping the group stops the server and the models it runs too.
    proc = subprocess.Popen(argv, stdin=subprocess.DEVNULL, stdout=sys.stderr, env=env)
    events = []
    for sig in (signal.SIGTERM, signal.SIGINT, signal.SIGHUP):
        signal.signal(sig, lambda s, _f: events.append(s))

    probe = "127.0.0.1" if host in ("", "0.0.0.0") else "::1" if host == "::" else host
    base = f"http://{'[' + probe + ']' if ':' in probe else probe}:{port}"
    ready = False
    deadline = time.monotonic() + READY_TIMEOUT
    stopping = False
    kill_at = None

    def stop():
        nonlocal stopping, kill_at
        stopping = True
        kill_at = time.monotonic() + STOP_GRACE
        proc.terminate()

    while True:
        try:
            code = proc.wait(timeout=0.1 if not ready else 0.5)
        except subprocess.TimeoutExpired:
            code = None
        if code is not None:
            break
        if kill_at is not None and time.monotonic() > kill_at:
            log(f"{B.SERVER} did not stop within {STOP_GRACE}s of SIGTERM; killing it")
            proc.kill()
            kill_at = None
        while events:
            sig = events.pop(0)
            if sig == signal.SIGHUP and ready:
                # A reload that fails leaves the server serving what it
                # served before (proposal 0002, section 7).
                try:
                    fresh = scan(dirs, derived)
                    B.prepare(state, fresh, host, server_args)
                    B.reload(base, state, server_args)
                    models = fresh
                    log(f"reloaded: {', '.join(models) or 'no carried models'}")
                except Exception as e:  # noqa: BLE001 - any failure keeps serving
                    log(f"warning: reload failed, still serving what was served before: {e}")
                    try:
                        B.prepare(state, models, host, server_args)
                    except Exception as e2:  # noqa: BLE001
                        log(f"warning: cannot restore the state of the last reload: {e2}")
            elif sig != signal.SIGHUP and not stopping:
                stop()
        if not ready and not stopping:
            try:
                with urllib.request.urlopen(f"{base}{B.HEALTH_PATH}", timeout=2) as r:
                    ready = r.status == 200
            except (OSError, urllib.error.URLError):
                pass
            if ready and hasattr(B, "started"):
                try:
                    B.started(base, state, server_args)
                except Exception as e:  # noqa: BLE001 - any failure stops the server
                    ready = False
                    stop()
                    print(f"error other {B.SERVER} started, but the gateway could not hand it the models: {e}",
                          flush=True)
                    continue
            if ready:
                print("ready", flush=True)
            elif time.monotonic() > deadline:
                stop()
                print(f"error other {B.SERVER} did not answer at {base} within {READY_TIMEOUT}s", flush=True)
    if stopping:
        sys.exit(0 if ready else 1)
    if not ready:
        emit_error("other", f"{B.SERVER} exited with status {code} before it was ready")
    log(f"{B.SERVER} exited with status {code}")
    sys.exit(code or 1)


def get_json(url, headers=None):
    req = urllib.request.Request(url, headers=headers or {})
    with urllib.request.urlopen(req, timeout=10) as r:
        return json.load(r)


def cmd_status(args):
    if len(args) == 2 and args[0] == "--url":
        url = args[1]
    elif len(args) == 1 and args[0].startswith("--url="):
        url = args[0].split("=", 1)[1]
    else:
        die_usage("status takes --url <url>")
    base = url.rstrip("/")
    if base.endswith("/v1"):
        base = base[:-3]
    try:
        out = B.status(base)
    except (OSError, ValueError, urllib.error.URLError) as e:
        log(f"cannot ask {base}/v1/models: {e}")
        sys.exit(1)
    print(json.dumps({"models": out}, indent=2))


def die_usage(msg):
    log(msg)
    print(__doc__.split("\n\n")[1].replace("<name>", B.NAME.removeprefix("agent-gateway-")), file=sys.stderr)
    sys.exit(2)


def main(backend):
    global B
    B = backend
    commands = {"describe": cmd_describe, "check": cmd_check, "serve": cmd_serve, "status": cmd_status}
    if len(sys.argv) < 2 or sys.argv[1] not in commands:
        die_usage(f"unknown command {sys.argv[1]!r}" if len(sys.argv) > 1 else "no command")
    problem = memory_override_problem()
    if problem and sys.argv[1] == "serve":
        emit_error("other", problem)
    elif problem and sys.argv[1] == "check":
        log(problem)
        sys.exit(2)
    commands[sys.argv[1]](sys.argv[2:])
