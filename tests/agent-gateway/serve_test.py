"""What lib/agent-gateway's serve does with a server that misbehaves,
which no real server in the agent-gateway-* builds can be made to do:
one that ignores SIGTERM, one that never answers, a reload that fails
while the backend prepares it, and a backend whose started hook (run
once the server answers, before ready) fails.

  python3 serve_test.py <dir holding agent_gateway.py>

Standard library only; needs a loopback interface.
"""

import atexit
import os
import shutil
import signal
import socket
import subprocess
import sys
import tempfile
import textwrap
import time
import urllib.request
from pathlib import Path

LIB = Path(sys.argv[1]).resolve()
WORK = Path(tempfile.mkdtemp(prefix="agent-gateway-serve-test."))

# A server that answers /health, writes its pid, and ignores SIGTERM
# when told to.
SERVER = WORK / "server.py"
SERVER.write_text(textwrap.dedent("""\
    import http.server, os, signal, sys
    port, pidfile = int(sys.argv[1]), sys.argv[2]
    if os.environ.get("STUB_IGNORE_TERM"):
        signal.signal(signal.SIGTERM, signal.SIG_IGN)
    with open(pidfile, "w") as f:
        f.write(str(os.getpid()))
    class H(http.server.BaseHTTPRequestHandler):
        def do_GET(self):
            ok = self.path == "/health" and not os.environ.get("STUB_NO_HEALTH")
            self.send_response(200 if ok else 503)
            self.end_headers()
        def log_message(self, *a):
            pass
    http.server.HTTPServer(("127.0.0.1", port), H).serve_forever()
"""))

# The backend: no models, the server above, a prepare that fails while
# STUB_FAIL_FLAG names a file that exists.
BACKEND = WORK / "stub_gateway.py"
BACKEND.write_text(textwrap.dedent(f"""\
    import os, sys
    sys.path.insert(0, {str(LIB)!r})
    import agent_gateway as ag
    NAME = "agent-gateway-stub"
    SERVER = "stub"
    VERSION = "0"
    PLATFORMS = []
    FORMATS = []
    PROTOCOLS = []
    DEFAULT_PORT = 1
    DESCRIBE_EXTRA = {{}}
    HEALTH_PATH = "/health"
    def check_files(d, m, mid):
        raise ag.Skip("format", "stub")
    def prepare(state, models, host, server_args):
        if os.path.exists(os.environ["STUB_FAIL_FLAG"]):
            raise RuntimeError("prepare failed on purpose")
    def command(state, host, port, server_args):
        return [sys.executable, {str(SERVER)!r}, str(port), os.environ["STUB_PIDFILE"]], None
    def reload(base, state, server_args):
        pass
    def started(base, state, server_args):
        if os.environ.get("STUB_STARTED_FILE"):
            with open(os.environ["STUB_STARTED_FILE"], "a") as f:
                f.write(base + "\\n")
        if os.environ.get("STUB_STARTED_FAIL"):
            raise RuntimeError("started failed on purpose")
    def status(base):
        return []
    if __name__ == "__main__":
        ag.STOP_GRACE = 1
        ag.READY_TIMEOUT = int(os.environ.get("STUB_READY_TIMEOUT", "30"))
        ag.main(sys.modules[__name__])
"""))


STARTED = []  # every gateway and server pid, killed on the way out


@atexit.register
def cleanup():
    for pid in STARTED:
        try:
            os.kill(pid, signal.SIGKILL)
        except OSError:
            pass
    shutil.rmtree(WORK, ignore_errors=True)


def fail(msg):
    print(f"serve_test: {msg}", file=sys.stderr)
    sys.exit(1)


def free_port():
    with socket.socket() as s:
        s.bind(("127.0.0.1", 0))
        return s.getsockname()[1]


def alive(pid):
    try:
        os.kill(pid, 0)
    except ProcessLookupError:
        return False
    # serve waits for the server, so a stopped one is not left a zombie.
    return True


def start(name, dirs=(), server_args=(), **env):
    port = free_port()
    pidfile = WORK / f"{name}.pid"
    out = open(WORK / f"{name}.out", "w")
    err = open(WORK / f"{name}.err", "w")
    e = dict(os.environ, STUB_PIDFILE=str(pidfile), STUB_FAIL_FLAG=str(WORK / f"{name}.fail"))
    e.pop("AGENT_STACKS_MODELS_DIR", None)
    e.pop("FLOX_ENV", None)
    e.update(env)
    rest = ["--", *server_args] if server_args else []
    gw = subprocess.Popen([sys.executable, "-I", str(BACKEND), "serve", "--listen", f"127.0.0.1:{port}", *dirs, *rest],
                          stdout=out, stderr=err, env=e)
    STARTED.append(gw.pid)
    return gw, port, pidfile


def wait_for(cond, secs, what):
    deadline = time.monotonic() + secs
    while time.monotonic() < deadline:
        if cond():
            return
        time.sleep(0.1)
    fail(f"timed out waiting for {what}")


def read(name, ext):
    return (WORK / f"{name}.{ext}").read_text()


def server_pid(pidfile):
    wait_for(lambda: pidfile.exists() and pidfile.read_text(), 30, "the server's pid")
    pid = int(pidfile.read_text())
    STARTED.append(pid)
    return pid


# --- a server that ignores SIGTERM is killed after the grace period ---
gw, port, pidfile = start("stubborn", STUB_IGNORE_TERM="1")
wait_for(lambda: read("stubborn", "out") == "ready\n", 30, "ready")
pid = server_pid(pidfile)
gw.send_signal(signal.SIGTERM)
try:
    gw.wait(timeout=15)
except subprocess.TimeoutExpired:
    gw.kill()
    fail("serve did not stop a server that ignores SIGTERM")
wait_for(lambda: not alive(pid), 5, "the server to be killed")
if "killing it" not in read("stubborn", "err"):
    fail(f"serve did not say it killed the server: {read('stubborn', 'err')}")

# --- one that never answers is killed after the ready timeout ---------
gw, port, pidfile = start("silent", STUB_IGNORE_TERM="1", STUB_NO_HEALTH="1", STUB_READY_TIMEOUT="1")
pid = server_pid(pidfile)
try:
    code = gw.wait(timeout=15)
except subprocess.TimeoutExpired:
    gw.kill()
    fail("serve did not give up on a server that never answered")
if code == 0 or not read("silent", "out").startswith("error other "):
    fail(f"ready timeout: exit {code}, stdout {read('silent', 'out')!r}")
wait_for(lambda: not alive(pid), 5, "the silent server to be killed")

# --- a reload that fails keeps serving -------------------------------
gw, port, pidfile = start("reload")
wait_for(lambda: read("reload", "out") == "ready\n", 30, "ready")
(WORK / "reload.fail").touch()
gw.send_signal(signal.SIGHUP)
wait_for(lambda: "warning: reload failed" in read("reload", "err"), 10, "the reload warning")
time.sleep(0.5)
if gw.poll() is not None:
    fail(f"serve exited when a reload failed: {read('reload', 'err')}")
with urllib.request.urlopen(f"http://127.0.0.1:{port}/health", timeout=5) as r:
    if r.status != 200:
        fail("the server stopped answering after a failed reload")
(WORK / "reload.fail").unlink()
gw.send_signal(signal.SIGHUP)
wait_for(lambda: "reloaded: " in read("reload", "err"), 10, "the next reload")
gw.send_signal(signal.SIGTERM)
gw.wait(timeout=15)
if read("reload", "out") != "ready\n":
    fail(f"stdout holds more than ready: {read('reload', 'out')!r}")

# --- started runs once the server answers, before ready -------------
marker = WORK / "started.marker"
gw, port, pidfile = start("started", STUB_STARTED_FILE=str(marker))
wait_for(lambda: read("started", "out") == "ready\n", 30, "ready")
if not marker.exists() or marker.read_text() != f"http://127.0.0.1:{port}\n":
    fail(f"started was not run once with the server's base URL before ready: {marker.read_text() if marker.exists() else None!r}")
gw.send_signal(signal.SIGTERM)
gw.wait(timeout=15)

# --- a started that fails stops the server: no ready, an error --------
gw, port, pidfile = start("started-fail", STUB_STARTED_FAIL="1")
pid = server_pid(pidfile)
try:
    code = gw.wait(timeout=15)
except subprocess.TimeoutExpired:
    gw.kill()
    fail("serve kept running when started failed")
out = read("started-fail", "out")
if code == 0 or not out.startswith("error other ") or "started failed on purpose" not in out or "ready" in out:
    fail(f"a failing started: exit {code}, stdout {out!r}")
wait_for(lambda: not alive(pid), 5, "the server to be stopped after started failed")

# --- a Flox environment that is not a stack carries no models ---------
# Its share/agent-models is derived, not named, so its absence is said
# quietly; a models dir named and missing is a warning.
plain_env = WORK / "plain-env"
plain_env.mkdir()
gw, port, pidfile = start("plain-env", FLOX_ENV=str(plain_env))
wait_for(lambda: read("plain-env", "out") == "ready\n", 30, "ready")
err = read("plain-env", "err")
if f"no carried models ({plain_env}/share/agent-models does not exist)" not in err or "warning" in err:
    fail(f"a Flox environment with no carried models: {err}")
gw.send_signal(signal.SIGTERM)
gw.wait(timeout=15)
for name, how in (("named-dir", {"dirs": [str(WORK / "nowhere")]}),
                  ("env-dir", {"AGENT_STACKS_MODELS_DIR": str(WORK / "nowhere")})):
    gw, port, pidfile = start(name, FLOX_ENV=str(plain_env), **how)
    wait_for(lambda: read(name, "out") == "ready\n", 30, "ready")
    if f"warning: no models directory at {WORK / 'nowhere'}" not in read(name, "err"):
        fail(f"{name}: a missing models dir named explicitly: {read(name, 'err')}")
    gw.send_signal(signal.SIGTERM)
    gw.wait(timeout=15)

# --- server args may not move the server off --listen -----------------
# Each server takes its address as --host and --port, and the last one
# given wins, so one after `--` would bind where serve did not check,
# and where a backend did not decide its rules for. serve refuses it
# before it starts anything, in every spelling a server's parser takes:
# with its value apart or after '=', or shortened as argparse allows.
for i, args in enumerate((["--host", "0.0.0.0"], ["--host=0.0.0.0"], ["--port", "1"], ["--port=1"],
                          ["--config", "x.yaml", "--host", "0.0.0.0"], ["--hos", "0.0.0.0"], ["--po=1"])):
    name = f"moved-{i}"
    gw, port, pidfile = start(name, server_args=args)
    try:
        code = gw.wait(timeout=15)
    except subprocess.TimeoutExpired:
        gw.kill()
        fail(f"serve -- {' '.join(args)}: started")
    out = read(name, "out")
    if code == 0 or not out.startswith("error address ") or "--listen" not in out or out.count("\n") != 1:
        fail(f"serve -- {' '.join(args)}: exit {code}, stdout {out!r}")
    if pidfile.exists():
        fail(f"serve -- {' '.join(args)}: the server was started")
# An argument that only starts like one is the server's.
gw, port, pidfile = start("not-moved", server_args=["--hostname-file", "x", "--ports-open"])
wait_for(lambda: read("not-moved", "out") == "ready\n", 30, "ready with server args that do not move it")
gw.send_signal(signal.SIGTERM)
gw.wait(timeout=15)

print("agent-gateway: serve OK")
