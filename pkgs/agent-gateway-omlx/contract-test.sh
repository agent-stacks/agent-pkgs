# The agent-gateway contract (agent-stacks spec proposal 0002, section
# 7), run in the package's own build against the oMLX it pins:
# describe, check on every kind of model directory, serve with a real
# (tiny) MLX-loadable model, every protocol it names, status, reload,
# and stopping cleanly.
#
#   bash contract-test.sh <path to agent-gateway-omlx> <a tiny model dir>
#
# The model dir holds a Hugging Face snapshot mlx-lm loads: config.json,
# *.safetensors, the tokenizer and a chat template. Needs jq, curl,
# python3 and coreutils on PATH, a loopback interface, and Metal.
set -euo pipefail
gw=$1
tiny=$2
cd "$(mktemp -d)"
root=$PWD
export HOME=$root/home TMPDIR=$root/tmp
# Nothing borrowed: the HF cache is empty, so only carried models show.
export HF_HOME=$root/hf
mkdir -p "$HOME" "$TMPDIR" "$HF_HOME/hub"
unset AGENT_STACKS_MODELS_DIR FLOX_ENV HF_HUB_CACHE OMLX_BASE_PATH OMLX_API_KEY || true

fail() {
  echo "contract: $*" >&2
  exit 1
}

# --- describe --------------------------------------------------------
"$gw" describe >d.json
jq -e '.formats == ["mlx"]' d.json >/dev/null || fail "formats"
jq -e '.defaultPort == 8000' d.json >/dev/null || fail "defaultPort"
jq -e '.protocols | sort == ["anthropic-messages", "open-responses", "openai-chat-completions"]' d.json >/dev/null ||
  fail "protocols"
jq -e '.platforms == ["aarch64-darwin"]' d.json >/dev/null || fail "platforms"
jq -e '.minimumMacOS == "15.0"' d.json >/dev/null || fail "minimumMacOS"
jq -e '.version | type == "string" and length > 0' d.json >/dev/null || fail "version"

# --- a models dir with one of each kind -------------------------------
m=$root/env/share/agent-models
sz() { stat -L -c %s "$1" 2>/dev/null || stat -L -f %z "$1"; }
wsize=$(sz "$tiny/model.safetensors")
csize=$(sz "$tiny/config.json")
files='[{"path":"config.json","role":"config","size":'"$csize"'},{"path":"model.safetensors","role":"weights","size":'"$wsize"'}]'
mk() { # <dir> <json>
  mkdir -p "$m/$1"
  printf '%s\n' "$2" >"$m/$1/model.json"
}
snapshot() { # <dir>: links to every file of the tiny model
  mkdir -p "$1"
  for f in "$tiny"/*; do ln -s "$f" "$1/$(basename "$f")"; done
}
mk tiny '{"schemaVersion":1,"id":"tiny","layout":"plain","format":"mlx","entry":"files/","files":'"$files"'}'
snapshot "$m/tiny/files"
# The HF cache layout, as a carried model: snapshot files -> blobs.
mk tiny-hf '{"schemaVersion":1,"id":"tiny-hf","layout":"hf-cache","format":"mlx","entry":"files/models--o--r/snapshots/abc/","files":'"$files"'}'
c=$m/tiny-hf/files/models--o--r
mkdir -p "$c/blobs" "$c/refs" "$c/snapshots/abc"
for f in "$tiny"/*; do
  ln -s "$f" "$c/blobs/$(basename "$f").blob"
  ln -s "../../blobs/$(basename "$f").blob" "$c/snapshots/abc/$(basename "$f")"
done
echo abc >"$c/refs/main"
mk gguf '{"schemaVersion":1,"id":"gguf","layout":"plain","format":"gguf","entry":"files/x.gguf"}'
mk remote '{"schemaVersion":1,"id":"remote","endpoint":{"url":"https://models.example.com/v1","model":"x","protocols":["anthropic-messages"]}}'
mkdir -p "$m/legacy-remote" && echo '{"url":"https://models.example.com/v1","model":"x","protocols":[]}' >"$m/legacy-remote/endpoint.json"
mk gone '{"schemaVersion":1,"id":"gone","layout":"plain","format":"mlx","entry":"files/"}'
ln -s "$root/nowhere" "$m/gone/files"
mk short '{"schemaVersion":1,"id":"short","layout":"plain","format":"mlx","entry":"files/","files":[{"path":"model.safetensors","role":"weights","size":1}]}'
snapshot "$m/short/files"
mk odd '{"schemaVersion":1,"id":"odd","layout":"tarball","format":"mlx","entry":"files/"}'
mk noconfig '{"schemaVersion":1,"id":"noconfig","layout":"plain","format":"mlx","entry":"files/"}'
mkdir -p "$m/noconfig/files" && ln -s "$tiny/model.safetensors" "$m/noconfig/files/"
mk noweights '{"schemaVersion":1,"id":"noweights","layout":"plain","format":"mlx","entry":"files/"}'
mkdir -p "$m/noweights/files" && ln -s "$tiny/config.json" "$m/noweights/files/"
mk quant '{"schemaVersion":1,"id":"quant","layout":"plain","format":"mlx","entry":"files/","config":{"quantization":{"bits":8,"groupSize":64}}}'
snapshot "$m/quant/files"
mk shard '{"schemaVersion":1,"id":"shard","layout":"plain","format":"mlx","entry":"files/"}'
mkdir -p "$m/shard/files" && ln -s "$tiny/config.json" "$m/shard/files/"
ln -s "$tiny/model.safetensors" "$m/shard/files/model-00001-of-00002.safetensors"
echo '{"weight_map":{"a":"model-00001-of-00002.safetensors","b":"model-00002-of-00002.safetensors"}}' \
  >"$m/shard/files/model.safetensors.index.json"
mk bad-id '{"schemaVersion":1,"id":"a/b","layout":"plain","format":"mlx","entry":"files/"}'
mkdir -p "$m/broken" && echo '{nope' >"$m/broken/model.json"
mkdir -p "$m/empty"
mk both '{"schemaVersion":1,"id":"both","layout":"plain","format":"mlx","entry":"files/","endpoint":{"url":"https://models.example.com/v1","model":"x"}}'
mk hidden '{"schemaVersion":1,"id":".tiny","layout":"plain","format":"mlx","entry":"files/"}'
# Fields of the wrong type: model-json skips, not a traceback.
mk ep-string '{"schemaVersion":1,"id":"ep-string","endpoint":"https://models.example.com/v1"}'
mk path-number '{"schemaVersion":1,"id":"path-number","layout":"plain","format":"mlx","entry":"files/","files":[{"path":7,"role":"weights"}]}'
mk config-list '{"schemaVersion":1,"id":"config-list","layout":"plain","format":"mlx","entry":"files/","config":[]}'
# Named by its id, which any character but '/' and ':' may make up.
wide='Tiny (Q8) #1 é'
mk wide '{"schemaVersion":1,"id":"'"$wide"'","layout":"plain","format":"mlx","entry":"files/"}'
snapshot "$m/wide/files"
# No id: named by its directory.
mk noid '{"schemaVersion":1,"layout":"plain","format":"mlx","entry":"files/"}'
snapshot "$m/noid/files"
# A second models dir: its tiny loses to the first dir's, its own model
# is served.
m2=$root/env2/share/agent-models
mkdir -p "$m2/tiny-again" "$m2/second"
printf '%s\n' '{"schemaVersion":1,"id":"tiny","layout":"plain","format":"mlx","entry":"files/"}' >"$m2/tiny-again/model.json"
printf '%s\n' '{"schemaVersion":1,"id":"second","layout":"plain","format":"mlx","entry":"files/"}' >"$m2/second/model.json"
snapshot "$m2/tiny-again/files"
snapshot "$m2/second/files"

# --- check -----------------------------------------------------------
line() { # <model> -> the one line check prints for it
  grep "^$1 " check.out || fail "check printed nothing for $1: $(cat check.out)"
}
# Exit 0: a skip is an answer, not a failure.
"$gw" check "$m"/* >check.out 2>check.err || fail "check exited non-zero when it skipped models"
[ "$(wc -l <check.out)" -eq "$(ls "$m" | wc -l)" ] || fail "check: one line per model: $(cat check.out)"
[ "$(line tiny)" = "tiny ok" ] || fail "tiny: $(line tiny)"
[ "$(line tiny-hf)" = "tiny-hf ok" ] || fail "tiny-hf: $(line tiny-hf)"
line gguf | grep -q '^gguf skip format ' || fail "gguf: $(line gguf)"
line remote | grep -q '^remote skip endpoint ' || fail "remote: $(line remote)"
line legacy-remote | grep -q '^legacy-remote skip endpoint ' || fail "legacy-remote: $(line legacy-remote)"
for w in gone short noconfig noweights quant shard; do
  line $w | grep -q "^$w skip weights " || fail "$w: $(line $w)"
done
line odd | grep -q '^odd skip layout ' || fail "odd: $(line odd)"
for w in bad-id broken empty both hidden ep-string path-number config-list; do
  line $w | grep -q "^$w skip model-json " || fail "$w: $(line $w)"
done
grep -qxF "$wide ok" check.out || fail "wide: $(cat check.out)"
[ "$(line noid)" = "noid ok" ] || fail "noid: $(line noid)"
[ "$("$gw" check "$m2/tiny-again")" = "tiny ok" ] || fail "check names a model by its id"
# A model.json path is the same as its directory.
[ "$("$gw" check "$m/tiny/model.json")" = "tiny ok" ] || fail "check by model.json"
# Too big for this host, a host it does not run on, a macOS too old.
# The memory limit is Metal's recommended working set, asked of
# oMLX's own MLX, not the flat fallback.
lib=$(dirname "$(readlink -f "$gw")")/../libexec/agent-gateway-omlx
mlxpy=$(sed -n 's/^MLX_PYTHON = "\(.*\)"$/\1/p' "$lib/gateway.py")
ws=$("$mlxpy" -I -c 'import mlx.core as mx; print(mx.device_info()["max_recommended_working_set_size"])') ||
  fail "oMLX's MLX cannot ask Metal"
[ "$ws" -gt 0 ] 2>/dev/null || fail "recommended working set: $ws"
limit=$(python3 -I -c 'import sys; sys.path.insert(0, sys.argv[1]); import gateway; print(gateway.ag.metal_memory_limit(gateway.metal_working_set))' "$lib")
[ "$limit" = "$ws" ] || fail "memory limit $limit is not Metal's $ws"
echo "agent-gateway-omlx: memory limit $limit (Metal recommended working set)"
AGENT_GATEWAY_MEMORY_BYTES=1000 "$gw" check "$m/tiny" | grep -q '^tiny skip memory ' || fail "memory"
AGENT_GATEWAY_PLATFORM=x86_64-linux "$gw" check "$m/tiny" | grep -q '^tiny skip platform ' || fail "platform"
AGENT_GATEWAY_MACOS_VERSION=14.6 "$gw" check "$m/tiny" | grep -q '^tiny skip host ' || fail "host"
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
# The models dir from the environment; a server argument passed through.
AGENT_STACKS_MODELS_DIR=$m:$m2 "$gw" serve --listen "127.0.0.1:$port" -- --no-cache >serve.out 2>serve.err &
pid=$!
stop() { kill "$pid" 2>/dev/null || true; }
trap stop EXIT
for _ in $(seq 1500); do
  [ -s serve.out ] && break
  kill -0 "$pid" 2>/dev/null || break
  sleep 0.1
done
[ "$(cat serve.out)" = ready ] || fail "serve did not print ready: $(cat serve.out) $(tail -20 serve.err)"
grep -q 'gguf skip format' serve.err || fail "serve did not warn about the skipped gguf model"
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

# --- status ----------------------------------------------------------
"$gw" status --url "$url/v1" >status.json
jq -e '.models | length == 5' status.json >/dev/null || fail "status: $(cat status.json)"
jq -e '.models[] | select(.id == "tiny") | .loaded == true and .contextLength == 40960' status.json >/dev/null ||
  fail "status of the loaded model: $(cat status.json)"
jq -e '.models[] | select(.id == "tiny-hf") | .loaded == false and .contextLength == 40960' status.json >/dev/null ||
  fail "status of the unloaded model: $(cat status.json)"
# A carried model has no path, tiny-hf's cache layout included: only a
# borrowed one does.
jq -e '[.models[] | keys] | all(. == ["contextLength", "id", "loaded"])' status.json >/dev/null ||
  fail "status shape: $(cat status.json)"
# Without /v1 too.
"$gw" status --url "$url" | jq -e '.models | length == 5' >/dev/null || fail "status without /v1"

# --- SIGHUP re-reads the models dirs ---------------------------------
mk late '{"schemaVersion":1,"id":"late","layout":"plain","format":"mlx","entry":"files/"}'
snapshot "$m/late/files"
kill -HUP "$pid"
for _ in $(seq 100); do
  curl -fsS "$url/v1/models" | jq -e '[.data[].id] | index("late")' >/dev/null 2>&1 && break
  sleep 0.1
done
[ "$(curl -fsS "$url/v1/models" | jq -c '[.data[].id] | sort')" = "$(jq -cn --arg w "$wide" '["late","noid","second","tiny","tiny-hf",$w] | sort')" ] ||
  fail "after SIGHUP: $(curl -fsS "$url/v1/models") $(tail -5 serve.err)"
# A reload that fails warns and keeps serving what it served.
if [ "$(id -u)" != 0 ]; then
  chmod 000 "$m2"
  kill -HUP "$pid"
  for _ in $(seq 100); do grep -q 'reload failed' serve.err && break; sleep 0.1; done
  chmod 755 "$m2"
  grep -q 'warning: reload failed' serve.err || fail "no reload warning: $(tail -5 serve.err)"
  kill -0 "$pid" 2>/dev/null || fail "serve exited when a reload failed: $(tail -5 serve.err)"
  [ "$(curl -fsS "$url/v1/models" | jq -c '[.data[].id] | sort')" = "$(jq -cn --arg w "$wide" '["late","noid","second","tiny","tiny-hf",$w] | sort')" ] ||
    fail "after a failed reload: $(curl -fsS "$url/v1/models") $(tail -5 serve.err)"
fi

# --- a taken address -------------------------------------------------
if "$gw" serve --listen "127.0.0.1:$port" "$m" >taken.out 2>/dev/null; then fail "served on a taken port"; fi
grep -q '^error address ' taken.out || fail "taken port: $(cat taken.out)"
[ "$(wc -l <taken.out)" -eq 1 ] || fail "taken port: more than one line"

# --- SIGTERM stops everything ----------------------------------------
kill -TERM "$pid"
for _ in $(seq 200); do kill -0 "$pid" 2>/dev/null || break; sleep 0.1; done
if kill -0 "$pid" 2>/dev/null; then fail "serve still running after SIGTERM"; fi
trap - EXIT
[ "$(cat serve.out)" = ready ] || fail "stdout holds more than ready: $(cat serve.out)"
if curl -fsS "$url/health" >/dev/null 2>&1; then fail "oMLX still answering after SIGTERM"; fi
# The state it wrote (links, settings, logs) is gone, and the home it
# ran under was never written.
if ls "$TMPDIR" | grep -q '^agent-gateway-omlx'; then fail "state left in $TMPDIR: $(ls "$TMPDIR")"; fi
# oMLX writes ~/.omlx/bin/omlx-cluster-python whatever its base path.
[ ! -e "$HOME/.omlx" ] || fail "wrote to ~/.omlx: $(find "$HOME/.omlx")"
[ -z "$(ls -A "$HOME")" ] || fail "wrote to HOME: $(ls -A "$HOME")"

# --- borrowed: the Hugging Face cache, nothing carried ----------------
# What `hf download` leaves: refs/main names a snapshot of links to
# blobs. oMLX names the model by its cache directory, and takes a
# repository for MLX by its weights' metadata or by an "mlx" in its
# name: the tiny model's weights say nothing, so the same files under
# another name are passed over. No token, and a Hub that cannot be
# reached: the cache is enough.
hub=$root/borrowed/hub
commit=0123456789abcdef0123456789abcdef01234567
cached() { # <repo dir>
  local c=$hub/$1
  mkdir -p "$c/blobs" "$c/refs" "$c/snapshots/$commit"
  for f in "$tiny"/*; do
    ln -s "$f" "$c/blobs/$(basename "$f").blob"
    ln -s "../../blobs/$(basename "$f").blob" "$c/snapshots/$commit/$(basename "$f")"
  done
  echo "$commit" >"$c/refs/main"
}
cached models--o--tiny-mlx
cached models--o--tiny
port=$(python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1",0)); print(s.getsockname()[1])')
url=http://127.0.0.1:$port
env -u HF_TOKEN HF_HUB_CACHE="$hub" HF_ENDPOINT=http://127.0.0.1:1 \
  "$gw" serve --listen "127.0.0.1:$port" >borrowed.out 2>borrowed.err &
pid=$!
trap stop EXIT
for _ in $(seq 1500); do
  [ -s borrowed.out ] && break
  kill -0 "$pid" 2>/dev/null || break
  sleep 0.1
done
[ "$(cat borrowed.out)" = ready ] || fail "serve with borrowed models did not print ready: $(cat borrowed.out) $(tail -20 borrowed.err)"
grep -qF "borrowed models from the Hugging Face cache at $hub too" borrowed.err ||
  fail "serve did not name the Hugging Face cache: $(head -5 borrowed.err)"
[ "$(curl -fsS "$url/v1/models" | jq -c '[.data[].id]')" = '["o--tiny-mlx"]' ] ||
  fail "borrowed: served $(curl -fsS "$url/v1/models" | jq -c '[.data[].id]')"
curl -fsS "$url/v1/chat/completions" -H 'content-type: application/json' \
  -d '{"model":"o--tiny-mlx","messages":[{"role":"user","content":"Once upon a time"}],"max_tokens":8}' >bchat.json ||
  fail "borrowed chat: $(tail -20 borrowed.err)"
jq -e '.choices[0].message | has("content")' bchat.json >/dev/null || fail "borrowed chat: $(cat bchat.json)"
# status names the snapshot directory in the cache oMLX loads it from.
"$gw" status --url "$url" >bstatus.json
jq -e --arg p "$hub/models--o--tiny-mlx/snapshots/$commit" \
  '.models | length == 1 and .[0].id == "o--tiny-mlx" and .[0].path == $p' bstatus.json >/dev/null ||
  fail "status of a borrowed model: $(cat bstatus.json)"
kill -TERM "$pid"
for _ in $(seq 200); do kill -0 "$pid" 2>/dev/null || break; sleep 0.1; done
if kill -0 "$pid" 2>/dev/null; then fail "serve with borrowed models still running after SIGTERM"; fi
trap - EXIT
echo "agent-gateway-omlx: contract OK"
