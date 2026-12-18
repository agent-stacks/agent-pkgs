# The agent-gateway contract (agent-stacks spec proposal 0002, section
# 7), run in the package's own build against the LiteLLM it pins:
# describe, check, serve with a config of two aliases in front of a
# backend gateway, every protocol it names, status, a changed config
# moving an alias to another backend model, no provider key its config
# does not name reaching LiteLLM, and stopping cleanly.
#
#   bash contract-test.sh <path to agent-gateway-litellm> <fake-backend.py>
#
# The backend is fake-backend.py: a gateway that speaks only chat
# completions and answers with the model it was asked for, so every
# request shows which backend model an alias reached.
#
# Needs jq, curl, python3 and coreutils on PATH, and a loopback interface.
set -euo pipefail
gw=$1
backend=$2
cd "$(mktemp -d)"
root=$PWD
export HOME=$root/home TMPDIR=$root/tmp
mkdir -p "$HOME" "$TMPDIR"
unset AGENT_STACKS_MODELS_DIR FLOX_ENV LITELLM_MASTER_KEY LITELLM_CORS_ORIGINS || true

fail() {
  echo "contract: $*" >&2
  exit 1
}
free_port() {
  python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1",0)); print(s.getsockname()[1])'
}
pids=()
stop_all() { for p in "${pids[@]}"; do kill "$p" 2>/dev/null || true; done; }
trap stop_all EXIT

# --- describe --------------------------------------------------------
"$gw" describe >d.json
# A router runs no model files.
jq -e '.formats == []' d.json >/dev/null || fail "formats"
jq -e '.router == true' d.json >/dev/null || fail "router"
jq -e '.defaultPort == 4000' d.json >/dev/null || fail "defaultPort"
jq -e '.protocols | sort == ["anthropic-messages", "open-responses", "openai-chat-completions"]' d.json >/dev/null ||
  fail "protocols"
jq -e '.platforms | index("aarch64-darwin") and index("x86_64-linux") and index("aarch64-linux")' d.json >/dev/null ||
  fail "platforms"
jq -e '.version | type == "string" and length > 0' d.json >/dev/null || fail "version"

# --- check: every model with files is skipped -------------------------
m=$root/env/share/agent-models
mk() { # <dir> <json>
  mkdir -p "$m/$1"
  printf '%s\n' "$2" >"$m/$1/model.json"
}
mk tiny '{"schemaVersion":1,"id":"tiny","layout":"plain","format":"gguf","entry":"files/x.gguf"}'
mk remote '{"schemaVersion":1,"id":"remote","endpoint":{"url":"https://models.example.com/v1","model":"x"}}'
mkdir -p "$m/broken" && echo '{nope' >"$m/broken/model.json"
"$gw" check "$m"/* >check.out || fail "check exited non-zero when it skipped models"
[ "$(wc -l <check.out)" -eq 3 ] || fail "check: one line per model: $(cat check.out)"
grep -q '^tiny skip format ' check.out || fail "tiny: $(cat check.out)"
grep -q '^remote skip endpoint ' check.out || fail "remote: $(cat check.out)"
grep -q '^broken skip model-json ' check.out || fail "broken: $(cat check.out)"
if "$gw" check 2>/dev/null; then fail "check with no model accepted"; fi

# --- the backend -----------------------------------------------------
bport=$(free_port)
python3 -I "$backend" "$bport" model-a model-b 2>backend.err &
pids+=($!)
for _ in $(seq 100); do curl -fsS "http://127.0.0.1:$bport/v1/models" >/dev/null 2>&1 && break; sleep 0.1; done

# The router's config: two aliases, each a model of the backend. The
# backend speaks chat completions alone, so every protocol goes there.
config() { # <coder's backend model> <fast's backend model>
  cat >router.yaml <<EOF
model_list:
  - model_name: coder
    litellm_params:
      model: hosted_vllm/$1
      api_base: http://127.0.0.1:$bport/v1
      api_key: none
      use_chat_completions_api: true
    model_info:
      max_input_tokens: 40960
  - model_name: fast
    litellm_params:
      model: hosted_vllm/$2
      api_base: http://127.0.0.1:$bport/v1
      api_key: none
      use_chat_completions_api: true
router_settings:
  disable_cooldowns: true
EOF
}

start() { # <out> <err> <serve args>...
  local out=$1 err=$2
  shift 2
  "$gw" serve "$@" >"$out" 2>"$err" &
  pid=$!
  pids+=("$pid")
  for _ in $(seq 1200); do
    [ -s "$out" ] && break
    kill -0 "$pid" 2>/dev/null || break
    sleep 0.1
  done
  [ "$(cat "$out")" = ready ] || fail "serve did not print ready: $(cat "$out") $(tail -20 "$err")"
}
stop() { # <pid>
  kill -TERM "$1"
  for _ in $(seq 150); do kill -0 "$1" 2>/dev/null || break; sleep 0.1; done
  if kill -0 "$1" 2>/dev/null; then fail "serve still running after SIGTERM"; fi
}

# What an alias reaches, over one protocol.
chat() {
  curl -fsS "$url/v1/chat/completions" -H 'content-type: application/json' \
    -d '{"model":"'"$1"'","messages":[{"role":"user","content":"hi"}],"max_tokens":8}' |
    jq -r '.choices[0].message.content'
}
messages() {
  curl -fsS "$url/v1/messages" -H 'content-type: application/json' -H 'anthropic-version: 2023-06-01' \
    -d '{"model":"'"$1"'","max_tokens":8,"messages":[{"role":"user","content":"hi"}]}' |
    jq -r 'select(.type == "message") | .content[0].text'
}
messages_stream() {
  curl -fsSN "$url/v1/messages" -H 'content-type: application/json' -H 'anthropic-version: 2023-06-01' \
    -d '{"model":"'"$1"'","max_tokens":8,"stream":true,"messages":[{"role":"user","content":"hi"}]}' |
    sed -n 's/^data: //p' | jq -rj 'select(.type == "content_block_delta") | .delta.text'
}
responses() {
  curl -fsS "$url/v1/responses" -H 'content-type: application/json' \
    -d '{"model":"'"$1"'","input":"hi","max_output_tokens":8,"store":false}' |
    jq -r 'select(.object == "response") | .output[] | select(.type == "message") | .content[0].text'
}

# --- serve -----------------------------------------------------------
config model-a model-b
port=$(free_port)
url=http://127.0.0.1:$port
# The config is LiteLLM's own, passed through after --. The models
# directory holds no model a router serves: each is skipped with a
# warning.
start serve.out serve.err --listen "127.0.0.1:$port" "$m" -- --config router.yaml
spid=$pid
grep -q 'tiny skip format' serve.err || fail "serve did not warn about the skipped model"

curl -fsS "$url/v1/models" >models.json
jq -e '.object == "list"' models.json >/dev/null || fail "/v1/models is not a list"
[ "$(jq -c '[.data[].id] | sort' models.json)" = '["coder","fast"]' ] || fail "served $(jq -c '[.data[].id]' models.json)"

# Every protocol describe names, at its path, reaches the backend model
# the alias names.
for p in chat messages messages_stream responses; do
  [ "$($p coder)" = "served by model-a" ] || fail "$p coder: $($p coder 2>&1) $(tail -20 serve.err)"
  [ "$($p fast)" = "served by model-b" ] || fail "$p fast: $($p fast 2>&1) $(tail -20 serve.err)"
done

# --- no browser origin -----------------------------------------------
# A web page sends its Origin: it gets no Access-Control-Allow-Origin,
# so the browser keeps the answer from it, and a preflight is refused.
curl -sS -o /dev/null -D cors.headers -H 'Origin: https://evil.example' "$url/v1/models"
if grep -qi '^access-control-allow-origin' cors.headers; then fail "CORS: $(cat cors.headers)"; fi
code=$(curl -sS -o /dev/null -D cors.headers -w '%{http_code}' -X OPTIONS -H 'Origin: https://evil.example' \
  -H 'Access-Control-Request-Method: POST' "$url/v1/chat/completions")
if grep -qi '^access-control-allow-origin' cors.headers; then fail "CORS preflight: $(cat cors.headers)"; fi
case $code in 2*) fail "CORS preflight allowed ($code)" ;; esac

# --- status ----------------------------------------------------------
"$gw" status --url "$url/v1" >status.json
# The window the config gives, and none where it gives none. A router
# loads nothing.
jq -e '.models == [{"id": "coder", "loaded": false, "contextLength": 40960},
                   {"id": "fast", "loaded": false, "contextLength": null}]' status.json >/dev/null ||
  fail "status: $(cat status.json)"
"$gw" status --url "$url" | jq -e '.models | length == 2' >/dev/null || fail "status without /v1"

# --- SIGHUP: the config is read only at a start ------------------------
kill -HUP "$spid"
for _ in $(seq 100); do grep -q 'reload failed' serve.err && break; sleep 0.1; done
grep -q 'warning: reload failed.*restart the gateway' serve.err || fail "no reload warning: $(tail -5 serve.err)"
kill -0 "$spid" 2>/dev/null || fail "serve exited on SIGHUP"
[ "$(chat coder)" = "served by model-a" ] || fail "after SIGHUP: $(tail -5 serve.err)"

# --- a taken address -------------------------------------------------
if "$gw" serve --listen "127.0.0.1:$port" -- --config router.yaml >taken.out 2>/dev/null; then fail "served on a taken port"; fi
grep -q '^error address ' taken.out || fail "taken port: $(cat taken.out)"
[ "$(wc -l <taken.out)" -eq 1 ] || fail "taken port: more than one line"

# --- server args may not move it off --listen -------------------------
# LiteLLM takes the last --host it is given: one after -- would bind
# every interface, while the gateway, reading --listen, took loopback
# and started it with no master key. serve refuses it, and nothing
# starts.
mport=$(free_port)
if timeout 120 "$gw" serve --listen "127.0.0.1:$mport" -- --config router.yaml --host 0.0.0.0 >moved.out 2>moved.err; then
  fail "served with --host after --"
fi
grep -q '^error address .*--listen' moved.out || fail "--host after --: $(cat moved.out) $(tail -5 moved.err)"
if curl -fsS "http://127.0.0.1:$mport/health/liveliness" >/dev/null 2>&1; then fail "LiteLLM started with --host after --"; fi

# --- SIGTERM stops everything ----------------------------------------
stop "$spid"
[ "$(cat serve.out)" = ready ] || fail "stdout holds more than ready: $(cat serve.out)"
if curl -fsS "$url/health/liveliness" >/dev/null 2>&1; then fail "LiteLLM still answering after SIGTERM"; fi

# --- an alias moved: only the router's config changes -----------------
# The role that names coder now runs on model-b, as the agent sees it:
# the same name, listed and served at the same URL.
config model-b model-b
start moved.out moved.err --listen "127.0.0.1:$port" -- --config router.yaml
[ "$(curl -fsS "$url/v1/models" | jq -c '[.data[].id] | sort')" = '["coder","fast"]' ] ||
  fail "moved: served $(curl -fsS "$url/v1/models")"
for p in chat messages responses; do
  [ "$($p coder)" = "served by model-b" ] || fail "moved $p coder: $($p coder 2>&1) $(tail -20 moved.err)"
done
stop "$pid"

# --- provider keys stay out of LiteLLM --------------------------------
# LiteLLM's pass-through routes (/anthropic, /openai, ...) forward a
# request upstream with the provider key from its environment, and
# with no master key any local caller may use them. The gateway hands
# LiteLLM no provider credential its config does not name, so they
# forward none of the user's. Both providers' upstream here is a stand-
# in that writes down what it is sent; a key the config names
# (os.environ/<NAME>) still reaches the backend that names it.
cat >upstream.py <<'PY'
import http.server, json, sys
class H(http.server.BaseHTTPRequestHandler):
    def answer(self):
        self.rfile.read(int(self.headers.get("content-length") or 0))
        with open(sys.argv[1], "a") as f:
            f.write(json.dumps({"path": self.path, "headers": dict(self.headers)}) + "\n")
        self.send_response(200)
        self.send_header("content-type", "application/json")
        self.send_header("content-length", "2")
        self.end_headers()
        self.wfile.write(b"{}")
    do_GET = do_POST = answer
    def log_message(self, *a):
        pass
s = http.server.ThreadingHTTPServer(("127.0.0.1", 0), H)
print(s.server_address[1], flush=True)
s.serve_forever()
PY
: >upstream.log
python3 -I upstream.py "$root/upstream.log" >upstream.port &
pids+=($!)
for _ in $(seq 100); do [ -s upstream.port ] && break; sleep 0.1; done
uport=$(cat upstream.port)
cat >named.yaml <<EOF
model_list:
  - model_name: named
    litellm_params:
      model: hosted_vllm/model-a
      api_base: http://127.0.0.1:$uport/v1
      api_key: os.environ/ROUTER_BACKEND_KEY
EOF
port=$(free_port)
url=http://127.0.0.1:$port
ANTHROPIC_API_KEY=canary-anthropic-key OPENAI_API_KEY=canary-openai-key AWS_SECRET_ACCESS_KEY=canary-aws-key \
  ROUTER_BACKEND_KEY=canary-named-key ANTHROPIC_API_BASE=http://127.0.0.1:$uport \
  OPENAI_API_BASE=http://127.0.0.1:$uport \
  start keys.out keys.err --listen "127.0.0.1:$port" -- --config named.yaml
curl -sS -o /dev/null "$url/anthropic/v1/messages" -H 'content-type: application/json' \
  -d '{"model":"claude-x","max_tokens":1,"messages":[{"role":"user","content":"hi"}]}' || true
curl -sS -o /dev/null "$url/openai/v1/chat/completions" -H 'content-type: application/json' \
  -d '{"model":"gpt-x","messages":[{"role":"user","content":"hi"}]}' || true
curl -sS -o /dev/null "$url/v1/chat/completions" -H 'content-type: application/json' \
  -d '{"model":"named","messages":[{"role":"user","content":"hi"}],"max_tokens":1}' || true
if grep -Eq 'canary-(anthropic|openai|aws)' upstream.log; then
  fail "LiteLLM forwarded a provider key its config does not name: $(cat upstream.log)"
fi
grep -q 'Bearer canary-named-key' upstream.log || fail "the key the config names did not reach its backend: $(cat upstream.log)"
stop "$pid"

# --- no config: serves no model, and is ready -------------------------
# What `agent-stacks check --live` runs.
port=$(free_port)
url=http://127.0.0.1:$port
start bare.out bare.err --listen "127.0.0.1:$port"
[ "$(curl -fsS "$url/v1/models" | jq -c '[.data[].id]')" = '[]' ] || fail "bare: served $(curl -fsS "$url/v1/models")"
"$gw" status --url "$url" | jq -e '.models == []' >/dev/null || fail "bare status"
stop "$pid"

# --- off loopback, LiteLLM's own rule: no master key, no start ----------
port=$(free_port)
"$gw" serve --listen "0.0.0.0:$port" >open.out 2>open.err && fail "served off loopback with no master key"
grep -q '^error other ' open.out || fail "off loopback: $(cat open.out)"
grep -q 'no master key' open.err || fail "off loopback: $(tail -5 open.err)"

echo "agent-gateway-litellm: contract OK"
