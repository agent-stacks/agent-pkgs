# The agent-gateway contract (agent-stacks spec proposal 0002, section
# 7), run in the package's own build against the llama-server it pins:
# describe, check on every kind of model directory, serve with a real
# (tiny) GGUF, every protocol it names, status, and stopping cleanly.
#
#   bash contract-test.sh <path to agent-gateway-llama-cpp> <a small GGUF> \
#     <platforms, as JSON> <acceleration, as JSON>
#
# The platforms and acceleration are what the package says describe
# reports: they differ between the default build and the CUDA one. The
# test itself runs on the CPU (`--device none`), so a CUDA build passes
# it on a machine with no GPU and no driver.
#
# Needs jq, curl, python3 and coreutils on PATH, and a loopback interface.
set -euo pipefail
gw=$1
gguf=$2
want_platforms=$3
want_acceleration=$4
cd "$(mktemp -d)"
root=$PWD
export HOME=$root/home TMPDIR=$root/tmp
# Nothing borrowed: the HF cache is empty, so only carried models show.
export HF_HOME=$root/hf HF_HUB_CACHE=$root/hf/hub LLAMA_CACHE=$root/hf/llama
mkdir -p "$HOME" "$TMPDIR" "$HF_HUB_CACHE" "$LLAMA_CACHE"
unset AGENT_STACKS_MODELS_DIR FLOX_ENV || true

fail() {
  echo "contract: $*" >&2
  exit 1
}

# A Hub that answers and writes down every request: serve never asks
# it, not for a carried model and not for a borrowed one, loaded or not.
# Models come from the stack or from the user's own `hf download`.
cat >hub.py <<'PY'
import http.server, sys
class H(http.server.BaseHTTPRequestHandler):
    def answer(self):
        with open(sys.argv[1], "a") as f:
            f.write(f"{self.command} {self.path}\n")
        self.send_response(503)
        self.send_header("content-length", "0")
        self.end_headers()
    do_GET = do_HEAD = do_POST = answer
    def log_message(self, *a):
        pass
s = http.server.HTTPServer(("127.0.0.1", 0), H)
print(s.server_address[1], flush=True)
s.serve_forever()
PY
: >hub.log
python3 hub.py "$root/hub.log" >hub.port &
hubpid=$!
for _ in $(seq 100); do [ -s hub.port ] && break; sleep 0.1; done
[ -s hub.port ] || fail "the stand-in Hub did not start"
hubport=$(cat hub.port)
export MODEL_ENDPOINT=http://127.0.0.1:$hubport/ HF_ENDPOINT=http://127.0.0.1:$hubport
no_hub() { # <when>
  # A Hub that died would refuse every request, and an empty log would
  # prove nothing.
  kill -0 "$hubpid" 2>/dev/null || fail "$1: the stand-in Hub is not running"
  [ ! -s "$root/hub.log" ] || fail "$1: serve asked the Hub: $(cat "$root/hub.log")"
}

# --- describe --------------------------------------------------------
"$gw" describe >d.json
jq -e '.formats == ["gguf"]' d.json >/dev/null || fail "formats"
jq -e '.defaultPort == 9931' d.json >/dev/null || fail "defaultPort"
jq -e '.protocols | sort == ["anthropic-messages", "open-responses", "openai-chat-completions"]' d.json >/dev/null ||
  fail "protocols"
jq -e --argjson p "$want_platforms" '.platforms == $p' d.json >/dev/null ||
  fail "platforms: $(jq -c .platforms d.json), not $want_platforms"
# The GPU backends llama-server is built with: "metal" on macOS, "cuda"
# for the CUDA build, none for the CPU-only Linux one.
jq -e --argjson a "$want_acceleration" '.acceleration == $a' d.json >/dev/null ||
  fail "acceleration: $(jq -c .acceleration d.json), not $want_acceleration"
jq -e '.version | type == "string" and length > 0' d.json >/dev/null || fail "version"

# --- a models dir with one of each kind -------------------------------
m=$root/env/share/agent-models
size=$(stat -L -c %s "$gguf" 2>/dev/null || stat -L -f %z "$gguf")
mk() { # <dir> <json>
  mkdir -p "$m/$1"
  printf '%s\n' "$2" >"$m/$1/model.json"
}
weights='[{"path":"stories.gguf","role":"weights","size":'"$size"'}]'
mk tiny '{"schemaVersion":1,"id":"tiny","layout":"plain","format":"gguf","entry":"files/stories.gguf","config":{"contextLength":2048},"files":'"$weights"'}'
mkdir -p "$m/tiny/files" && ln -s "$gguf" "$m/tiny/files/stories.gguf"
# The HF cache layout, as a carried model: snapshot file -> blob.
mk tiny-hf '{"schemaVersion":1,"id":"tiny-hf","layout":"hf-cache","format":"gguf","entry":"files/models--o--r/snapshots/abc/stories.gguf","files":'"$weights"'}'
mkdir -p "$m/tiny-hf/files/models--o--r/"{blobs,refs,snapshots/abc}
ln -s "$gguf" "$m/tiny-hf/files/models--o--r/blobs/deadbeef"
ln -s ../../blobs/deadbeef "$m/tiny-hf/files/models--o--r/snapshots/abc/stories.gguf"
echo abc >"$m/tiny-hf/files/models--o--r/refs/main"
mk mlx '{"schemaVersion":1,"id":"mlx","layout":"plain","format":"mlx","entry":"files/"}'
mk remote '{"schemaVersion":1,"id":"remote","endpoint":{"url":"https://models.example.com/v1","model":"x","protocols":["anthropic-messages"]}}'
mkdir -p "$m/legacy-remote" && echo '{"url":"https://models.example.com/v1","model":"x","protocols":[]}' >"$m/legacy-remote/endpoint.json"
mk gone '{"schemaVersion":1,"id":"gone","layout":"plain","format":"gguf","entry":"files/x.gguf"}'
mkdir -p "$m/gone/files" && ln -s "$root/nowhere.gguf" "$m/gone/files/x.gguf"
mk short '{"schemaVersion":1,"id":"short","layout":"plain","format":"gguf","entry":"files/stories.gguf","files":[{"path":"stories.gguf","role":"weights","size":1}]}'
mkdir -p "$m/short/files" && ln -s "$gguf" "$m/short/files/stories.gguf"
mk odd '{"schemaVersion":1,"id":"odd","layout":"tarball","format":"gguf","entry":"files/stories.gguf"}'
mk bad-id '{"schemaVersion":1,"id":"a/b","layout":"plain","format":"gguf","entry":"files/stories.gguf"}'
mkdir -p "$m/broken" && echo '{nope' >"$m/broken/model.json"
mkdir -p "$m/empty"
mk both '{"schemaVersion":1,"id":"both","layout":"plain","format":"gguf","entry":"files/stories.gguf","endpoint":{"url":"https://models.example.com/v1","model":"x"}}'
# Fields of the wrong type: model-json skips, not a traceback.
mk ep-string '{"schemaVersion":1,"id":"ep-string","endpoint":"https://models.example.com/v1"}'
mk path-number '{"schemaVersion":1,"id":"path-number","layout":"plain","format":"gguf","entry":"files/stories.gguf","files":[{"path":7,"role":"weights"}]}'
mk config-list '{"schemaVersion":1,"id":"config-list","layout":"plain","format":"gguf","entry":"files/stories.gguf","config":[]}'
# Named by its id, which any character but '/' and ':' may make up.
wide='Tiny (Q8) #1 é'
mk wide '{"schemaVersion":1,"id":"'"$wide"'","layout":"plain","format":"gguf","entry":"files/stories.gguf"}'
mkdir -p "$m/wide/files" && ln -s "$gguf" "$m/wide/files/stories.gguf"
# No id: named by its directory.
mk noid '{"schemaVersion":1,"layout":"plain","format":"gguf","entry":"files/stories.gguf"}'
mkdir -p "$m/noid/files" && ln -s "$gguf" "$m/noid/files/stories.gguf"
# A second models dir: its tiny loses to the first dir's, its own model
# is served.
m2=$root/env2/share/agent-models
mkdir -p "$m2/tiny-again/files" "$m2/second/files"
printf '%s\n' '{"schemaVersion":1,"id":"tiny","layout":"plain","format":"gguf","entry":"files/stories.gguf"}' >"$m2/tiny-again/model.json"
printf '%s\n' '{"schemaVersion":1,"id":"second","layout":"plain","format":"gguf","entry":"files/stories.gguf"}' >"$m2/second/model.json"
ln -s "$gguf" "$m2/tiny-again/files/stories.gguf"
ln -s "$gguf" "$m2/second/files/stories.gguf"

# --- check -----------------------------------------------------------
line() { # <model> -> the one line check prints for it
  grep "^$1 " check.out || fail "check printed nothing for $1: $(cat check.out)"
}
# Exit 0: a skip is an answer, not a failure.
"$gw" check "$m"/* >check.out 2>check.err || fail "check exited non-zero when it skipped models"
[ "$(wc -l <check.out)" -eq "$(ls "$m" | wc -l)" ] || fail "check: one line per model: $(cat check.out)"
[ "$(line tiny)" = "tiny ok" ] || fail "tiny: $(line tiny)"
[ "$(line tiny-hf)" = "tiny-hf ok" ] || fail "tiny-hf: $(line tiny-hf)"
line mlx | grep -q '^mlx skip format ' || fail "mlx: $(line mlx)"
line remote | grep -q '^remote skip endpoint ' || fail "remote: $(line remote)"
line legacy-remote | grep -q '^legacy-remote skip endpoint ' || fail "legacy-remote: $(line legacy-remote)"
line gone | grep -q '^gone skip weights ' || fail "gone: $(line gone)"
line short | grep -q '^short skip weights ' || fail "short: $(line short)"
line odd | grep -q '^odd skip layout ' || fail "odd: $(line odd)"
line bad-id | grep -q '^bad-id skip model-json ' || fail "bad-id: $(line bad-id)"
line broken | grep -q '^broken skip model-json ' || fail "broken: $(line broken)"
line empty | grep -q '^empty skip model-json ' || fail "empty: $(line empty)"
line both | grep -q '^both skip model-json ' || fail "both: $(line both)"
for w in ep-string path-number config-list; do
  line $w | grep -q "^$w skip model-json " || fail "$w: $(line $w)"
done
grep -qxF "$wide ok" check.out || fail "wide: $(cat check.out)"
[ "$(line noid)" = "noid ok" ] || fail "noid: $(line noid)"
[ "$("$gw" check "$m2/tiny-again")" = "tiny ok" ] || fail "check names a model by its id"
# A model.json path is the same as its directory.
[ "$("$gw" check "$m/tiny/model.json")" = "tiny ok" ] || fail "check by model.json"
# Too big for this host, and a host it does not run on.
# On macOS the memory limit is Metal's recommended working set, as
# llama-server's Metal backend reports it; elsewhere, or with no Metal
# device, three quarters of RAM.
lib=$(dirname "$(readlink -f "$gw")")/../libexec/agent-gateway-llama-cpp
limit=$(python3 -I -c 'import sys; sys.path.insert(0, sys.argv[1]); import gateway; print(gateway.ag.metal_memory_limit(gateway.metal_working_set))' "$lib")
[ "$limit" -gt 0 ] 2>/dev/null || fail "memory limit: $limit"
server=$(sed -n 's/^LLAMA_SERVER = "\(.*\)"$/\1/p' "$lib/gateway.py")
mib=$("$server" --list-devices 2>/dev/null | sed -n 's/^ *\(MTL[0-9]*\|Metal\): .*(\([0-9]*\) MiB, [0-9]* MiB free)$/\2/p' | head -1)
if [ "$(uname)" = Darwin ] && [ -n "$mib" ]; then
  [ "$limit" = "$((mib * 1048576))" ] || fail "memory limit $limit is not Metal's ${mib} MiB"
  echo "agent-gateway-llama-cpp: memory limit $limit (Metal recommended working set)"
else
  echo "agent-gateway-llama-cpp: memory limit $limit (three quarters of RAM)"
fi
AGENT_GATEWAY_MEMORY_BYTES=1000 "$gw" check "$m/tiny" | grep -q '^tiny skip memory ' || fail "memory"
AGENT_GATEWAY_PLATFORM=riscv64-linux "$gw" check "$m/tiny" | grep -q '^tiny skip platform ' || fail "platform"
if "$gw" check 2>/dev/null; then fail "check with no model accepted"; fi
# A memory override that is not a number is a plain error, for check
# and for serve.
if AGENT_GATEWAY_MEMORY_BYTES=lots "$gw" check "$m/tiny" >/dev/null 2>bad.err; then fail "check took a bad memory override"; fi
grep -q 'AGENT_GATEWAY_MEMORY_BYTES is .lots., not a whole number' bad.err || fail "bad memory override: $(cat bad.err)"
if grep -q Traceback bad.err; then fail "bad memory override: $(cat bad.err)"; fi
if AGENT_GATEWAY_MEMORY_BYTES=lots "$gw" serve "$m" >bad.out 2>/dev/null; then fail "serve took a bad memory override"; fi
grep -q '^error other AGENT_GATEWAY_MEMORY_BYTES' bad.out || fail "bad memory override: $(cat bad.out)"

# --- serve -----------------------------------------------------------
port=$(python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1",0)); print(s.getsockname()[1])')
url=http://127.0.0.1:$port
# The models dir from the environment; CPU only, which also shows the
# server arguments are passed through.
AGENT_STACKS_MODELS_DIR=$m:$m2 "$gw" serve --listen "127.0.0.1:$port" -- --device none -c 512 >serve.out 2>serve.err &
pid=$!
stop() { kill "$pid" "$hubpid" 2>/dev/null || true; }
trap stop EXIT
for _ in $(seq 600); do
  [ -s serve.out ] && break
  kill -0 "$pid" 2>/dev/null || break
  sleep 0.1
done
[ "$(cat serve.out)" = ready ] || fail "serve did not print ready: $(cat serve.out) $(tail -20 serve.err)"
grep -q 'skip format' serve.err || fail "serve did not warn about the skipped mlx model"
grep -q "tiny in $m2/tiny-again is already served" serve.err || fail "serve did not warn about the duplicate id"

curl -fsS "$url/v1/models" >models.json
jq -e '.object == "list"' models.json >/dev/null || fail "/v1/models is not a list"
[ "$(jq -c '[.data[].id] | sort' models.json)" = "$(jq -cn --arg w "$wide" '["noid","second","tiny","tiny-hf",$w] | sort')" ] || fail "served $(jq -c '[.data[].id]' models.json)"

# Every protocol describe names, at its path, loading the model on the
# first request.
curl -fsS "$url/v1/chat/completions" -H 'content-type: application/json' \
  -d '{"model":"tiny","messages":[{"role":"user","content":"Once upon a time"}],"max_tokens":8}' >chat.json ||
  fail "chat: $(tail -20 serve.err)"
jq -e '.choices[0].message | has("content")' chat.json >/dev/null || fail "chat: $(cat chat.json)"
curl -fsS "$url/v1/messages" -H 'content-type: application/json' -H 'anthropic-version: 2023-06-01' \
  -d '{"model":"tiny","max_tokens":8,"messages":[{"role":"user","content":"Once upon a time"}]}' >msg.json ||
  fail "messages: $(tail -20 serve.err)"
jq -e '.type == "message" and (.content | type == "array")' msg.json >/dev/null || fail "messages: $(cat msg.json)"
curl -fsS "$url/v1/responses" -H 'content-type: application/json' \
  -d '{"model":"tiny","input":"Once upon a time","max_output_tokens":8}' >resp.json ||
  fail "responses: $(tail -20 serve.err)"
jq -e '.object == "response"' resp.json >/dev/null || fail "responses: $(cat resp.json)"

# --- no browser origin -------------------------------------------------
# A web page in a browser sends its Origin: it gets no
# Access-Control-Allow-Origin, and llama-server refuses the request.
# Agents send none and are served, as above.
for path in /v1/models /v1/chat/completions; do
  code=$(curl -sS -o cors.body -D cors.headers -w '%{http_code}' -H 'Origin: https://evil.example' \
    -H 'content-type: application/json' "$url$path" \
    -d '{"model":"tiny","messages":[{"role":"user","content":"hi"}],"max_tokens":1}')
  if grep -qi '^access-control-allow-origin' cors.headers; then fail "CORS: $path allows $(grep -i '^access-control-allow-origin' cors.headers)"; fi
  case $code in 2*) fail "CORS: $path served a cross-origin request ($code)" ;; esac
done
curl -sS -o /dev/null -D cors.headers -X OPTIONS -H 'Origin: https://evil.example' \
  -H 'Access-Control-Request-Method: POST' "$url/v1/chat/completions"
if grep -qi '^access-control-allow-origin' cors.headers; then fail "CORS preflight: $(cat cors.headers)"; fi
if grep -q 'CORS allows all origins' serve.err; then fail "llama-server allows every origin: $(grep CORS serve.err)"; fi

# --- status ----------------------------------------------------------
"$gw" status --url "$url/v1" >status.json
jq -e '.models | length == 5' status.json >/dev/null || fail "status: $(cat status.json)"
jq -e '.models[] | select(.id == "tiny") | .loaded == true and .contextLength == 512' status.json >/dev/null ||
  fail "status of the loaded model: $(cat status.json)"
# Not loaded: the context it was trained for, from the GGUF header.
jq -e '.models[] | select(.id == "tiny-hf") | .loaded == false and .contextLength == 2048' status.json >/dev/null ||
  fail "status of the unloaded model: $(cat status.json)"
# A carried model has no path: only a borrowed one does.
jq -e '[.models[] | keys] | all(. == ["contextLength", "id", "loaded"])' status.json >/dev/null ||
  fail "status shape: $(cat status.json)"
# Without /v1 too.
"$gw" status --url "$url" | jq -e '.models | length == 5' >/dev/null || fail "status without /v1"

# --- SIGHUP re-reads the models dirs ---------------------------------
# A model added, and one whose model.json has a field of the wrong type,
# which is skipped with a warning and does not stop the reload.
mk late '{"schemaVersion":1,"id":"late","layout":"plain","format":"gguf","entry":"files/stories.gguf"}'
mkdir -p "$m/late/files" && ln -s "$gguf" "$m/late/files/stories.gguf"
mk late-bad '{"schemaVersion":1,"id":"late-bad","layout":"plain","format":"gguf","entry":"files/stories.gguf","files":[{"path":7}]}'
kill -HUP "$pid"
for _ in $(seq 100); do
  curl -fsS "$url/v1/models" | jq -e '[.data[].id] | index("late")' >/dev/null 2>&1 && break
  sleep 0.1
done
served="$(jq -cn --arg w "$wide" '["late","noid","second","tiny","tiny-hf",$w] | sort')"
[ "$(curl -fsS "$url/v1/models" | jq -c '[.data[].id] | sort')" = "$served" ] ||
  fail "after SIGHUP: $(curl -fsS "$url/v1/models") $(tail -5 serve.err)"
grep -q 'late-bad skip model-json' serve.err || fail "reload did not warn about late-bad: $(tail -5 serve.err)"
# A reload that fails warns and keeps serving what it served.
if [ "$(id -u)" != 0 ]; then
  chmod 000 "$m2"
  kill -HUP "$pid"
  for _ in $(seq 100); do grep -q 'reload failed' serve.err && break; sleep 0.1; done
  chmod 755 "$m2"
  grep -q 'warning: reload failed' serve.err || fail "no reload warning: $(tail -5 serve.err)"
  kill -0 "$pid" 2>/dev/null || fail "serve exited when a reload failed: $(tail -5 serve.err)"
  [ "$(curl -fsS "$url/v1/models" | jq -c '[.data[].id] | sort')" = "$served" ] ||
    fail "after a failed reload: $(curl -fsS "$url/v1/models") $(tail -5 serve.err)"
fi

# --- a taken address -------------------------------------------------
if "$gw" serve --listen "127.0.0.1:$port" "$m" >taken.out 2>/dev/null; then fail "served on a taken port"; fi
grep -q '^error address ' taken.out || fail "taken port: $(cat taken.out)"
[ "$(wc -l <taken.out)" -eq 1 ] || fail "taken port: more than one line"

# --- server args may not move it off --listen -------------------------
# llama-server takes the last --host it is given: one after -- would
# bind where serve did not check. serve refuses it, and nothing starts.
mport=$(python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1",0)); print(s.getsockname()[1])')
if timeout 120 "$gw" serve --listen "127.0.0.1:$mport" "$m" -- --device none --host 0.0.0.0 >moved.out 2>moved.err; then
  fail "served with --host after --"
fi
grep -q '^error address .*--listen' moved.out || fail "--host after --: $(cat moved.out) $(tail -5 moved.err)"
if curl -fsS "http://127.0.0.1:$mport/health" >/dev/null 2>&1; then fail "llama-server started with --host after --"; fi

# --- SIGTERM stops everything ----------------------------------------
kill -TERM "$pid"
for _ in $(seq 100); do kill -0 "$pid" 2>/dev/null || break; sleep 0.1; done
if kill -0 "$pid" 2>/dev/null; then fail "serve still running after SIGTERM"; fi
trap - EXIT
[ "$(cat serve.out)" = ready ] || fail "stdout holds more than ready: $(cat serve.out)"
if curl -fsS "$url/health" >/dev/null 2>&1; then fail "llama-server still answering after SIGTERM"; fi
# The state it wrote (links, preset) is gone.
if grep -rl "$m" "$TMPDIR" 2>/dev/null | grep -q .; then fail "state left in $TMPDIR"; fi

# --- borrowed: the Hugging Face cache, nothing carried ----------------
# What `hf download` leaves: refs/main names a snapshot of links to
# blobs. llama-server lists each GGUF whose name ends in a quantisation
# as <repo>:<QUANT>, and nothing else: not the MLX repository beside it.
# No token, and a Hub that is never asked: the cache is enough.
hub=$root/borrowed/hub
commit=0123456789abcdef0123456789abcdef01234567
cached() { # <repo dir> <file name> <target>
  mkdir -p "$hub/$1/blobs" "$hub/$1/refs" "$hub/$1/snapshots/$commit"
  ln -s "$3" "$hub/$1/blobs/$2.blob"
  ln -s "../../blobs/$2.blob" "$hub/$1/snapshots/$commit/$2"
  echo "$commit" >"$hub/$1/refs/main"
}
cached models--o--stories-GGUF stories-F32.gguf "$gguf"
echo '{}' >"$root/config.json"
cached models--o--stories-mlx config.json "$root/config.json"
cached models--o--stories-mlx model.safetensors "$gguf"
port=$(python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1",0)); print(s.getsockname()[1])')
url=http://127.0.0.1:$port
# In a Flox environment that is not a stack: it carries no models,
# which is said quietly.
mkdir -p "$root/plain-env"
env -u LLAMA_CACHE -u HF_TOKEN HF_HUB_CACHE="$hub" FLOX_ENV="$root/plain-env" \
  "$gw" serve --listen "127.0.0.1:$port" -- --device none -c 512 >borrowed.out 2>borrowed.err &
pid=$!
trap stop EXIT
for _ in $(seq 600); do
  [ -s borrowed.out ] && break
  kill -0 "$pid" 2>/dev/null || break
  sleep 0.1
done
[ "$(cat borrowed.out)" = ready ] || fail "serve with borrowed models did not print ready: $(cat borrowed.out) $(tail -20 borrowed.err)"
grep -qF "borrowed models from the Hugging Face cache at $hub too" borrowed.err ||
  fail "serve did not name the Hugging Face cache: $(head -5 borrowed.err)"
grep -qF "no carried models ($root/plain-env/share/agent-models does not exist)" borrowed.err ||
  fail "serve did not say the environment carries no models: $(head -5 borrowed.err)"
if grep -q 'warning: no models directory' borrowed.err; then fail "warned about a Flox environment with no models"; fi
[ "$(curl -fsS "$url/v1/models" | jq -c '[.data[].id]')" = '["o/stories-GGUF:F32"]' ] ||
  fail "borrowed: served $(curl -fsS "$url/v1/models" | jq -c '[.data[].id]')"
curl -fsS "$url/v1/chat/completions" -H 'content-type: application/json' \
  -d '{"model":"o/stories-GGUF:F32","messages":[{"role":"user","content":"Once upon a time"}],"max_tokens":8}' >bchat.json ||
  fail "borrowed chat: $(tail -20 borrowed.err)"
jq -e '.choices[0].message | has("content")' bchat.json >/dev/null || fail "borrowed chat: $(cat bchat.json)"
no_hub "loading a borrowed model"
# status names the file in the cache a borrowed model is loaded from:
# llama-server's own, once it is loaded.
"$gw" status --url "$url" >bstatus.json
jq -e --arg p "$hub/models--o--stories-GGUF/snapshots/$commit/stories-F32.gguf" \
  '.models == [{"id": "o/stories-GGUF:F32", "loaded": true, "contextLength": 512, "path": $p}]' bstatus.json >/dev/null ||
  fail "status of a loaded borrowed model: $(cat bstatus.json)"
# One downloaded while it runs is listed after SIGHUP.
cached models--o--later-GGUF later-Q8_0.gguf "$gguf"
kill -HUP "$pid"
for _ in $(seq 100); do
  curl -fsS "$url/v1/models" | jq -e '[.data[].id] | index("o/later-GGUF:Q8_0")' >/dev/null 2>&1 && break
  sleep 0.1
done
[ "$(curl -fsS "$url/v1/models" | jq -c '[.data[].id] | sort')" = '["o/later-GGUF:Q8_0","o/stories-GGUF:F32"]' ] ||
  fail "borrowed after SIGHUP: $(curl -fsS "$url/v1/models" | jq -c '[.data[].id]')"
# Not loaded, asking llama-server would load it: status finds the file
# in the cache it sees, the one serve reads here.
env -u LLAMA_CACHE HF_HUB_CACHE="$hub" "$gw" status --url "$url" >bstatus.json
jq -e --arg p "$hub/models--o--later-GGUF/snapshots/$commit/later-Q8_0.gguf" \
  '.models[] | select(.id == "o/later-GGUF:Q8_0") | .loaded == false and .path == $p' bstatus.json >/dev/null ||
  fail "status of an unloaded borrowed model: $(cat bstatus.json)"
# A cache status does not see holds no path, and none is guessed.
"$gw" status --url "$url" >bstatus.json
jq -e '.models[] | select(.id == "o/later-GGUF:Q8_0") | has("path") | not' bstatus.json >/dev/null ||
  fail "status guessed a path: $(cat bstatus.json)"
kill -TERM "$pid"
for _ in $(seq 100); do kill -0 "$pid" 2>/dev/null || break; sleep 0.1; done
if kill -0 "$pid" 2>/dev/null; then fail "serve with borrowed models still running after SIGTERM"; fi
no_hub "serve"
kill "$hubpid" 2>/dev/null || true
trap - EXIT
echo "agent-gateway-llama-cpp: contract OK"
