# The agent-gateway contract (agent-stacks spec proposal 0002, section
# 7), run in the package's own build against the Ollama it pins:
# describe, check on every kind of model directory, serve with a real
# (tiny) GGUF imported into Ollama's store, every protocol it names,
# status, reload, stopping cleanly, and status against an Ollama the
# gateway did not start.
#
#   bash contract-test.sh <path to agent-gateway-ollama> <a small GGUF>
#
# Needs jq, curl, python3 and coreutils on PATH, and a loopback interface.
set -euo pipefail
gw=$1
gguf=$2
cd "$(mktemp -d)"
root=$PWD
export HOME=$root/home TMPDIR=$root/tmp
# Nothing borrowed: the HF cache is empty, so only carried models show.
export HF_HOME=$root/hf HF_HUB_CACHE=$root/hf/hub
mkdir -p "$HOME" "$TMPDIR" "$HF_HUB_CACHE"
unset AGENT_STACKS_MODELS_DIR FLOX_ENV OLLAMA_HOST OLLAMA_MODELS OLLAMA_CONTEXT_LENGTH || true

fail() {
  echo "contract: $*" >&2
  exit 1
}

lib=$(dirname "$(readlink -f "$gw")")/../libexec/agent-gateway-ollama
ollama=$(sed -n 's/^OLLAMA = "\(.*\)"$/\1/p' "$lib/gateway.py")
[ -x "$ollama" ] || fail "no ollama at $ollama"
free_port() { python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1",0)); print(s.getsockname()[1])'; }

# --- describe --------------------------------------------------------
"$gw" describe >d.json
jq -e '.formats == ["gguf"]' d.json >/dev/null || fail "formats"
jq -e '.defaultPort == 11434' d.json >/dev/null || fail "defaultPort"
jq -e '.protocols | sort == ["anthropic-messages", "open-responses", "openai-chat-completions"]' d.json >/dev/null ||
  fail "protocols"
jq -e '.platforms | index("aarch64-darwin") and index("x86_64-linux") and index("aarch64-linux")' d.json >/dev/null ||
  fail "platforms"
# With no server up, ollama says only its own version.
jq -e --arg v "$("$ollama" --version 2>&1 | sed -n 's/.*version is \([^ ]*\).*/\1/p' | head -1)" \
  '.version == $v' d.json >/dev/null || fail "version: $(jq .version d.json)"

# --- a models dir with one of each kind -------------------------------
m=$root/env/share/agent-models
size=$(stat -L -c %s "$gguf" 2>/dev/null || stat -L -f %z "$gguf")
sha=$(sha256sum "$gguf" | cut -d' ' -f1)
mk() { # <dir> <json>
  mkdir -p "$m/$1"
  printf '%s\n' "$2" >"$m/$1/model.json"
}
weights='[{"path":"stories.gguf","role":"weights","size":'"$size"',"sha256":"'"$sha"'"}]'
mk tiny '{"schemaVersion":1,"id":"tiny","layout":"plain","format":"gguf","entry":"files/stories.gguf","config":{"contextLength":1024},"files":'"$weights"'}'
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
# An ID the spec allows that is not an Ollama model name: named by its
# directory, as an unusable ID is.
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
line wide | grep -q "^wide skip model-json id .* is not a name Ollama takes" || fail "wide: $(line wide)"
[ "$(line noid)" = "noid ok" ] || fail "noid: $(line noid)"
[ "$("$gw" check "$m2/tiny-again")" = "tiny ok" ] || fail "check names a model by its id"
# A model.json path is the same as its directory.
[ "$("$gw" check "$m/tiny/model.json")" = "tiny ok" ] || fail "check by model.json"
# Too big for this host, and a host it does not run on. Ollama reports
# no memory before it loads a model, so the limit is three quarters
# of RAM.
limit=$(python3 -I -c 'import sys; sys.path.insert(0, sys.argv[1]); import gateway; print(gateway.memory_limit())' "$lib")
[ "$limit" -gt 0 ] 2>/dev/null || fail "memory limit: $limit"
echo "agent-gateway-ollama: memory limit $limit (three quarters of RAM)"
AGENT_GATEWAY_MEMORY_BYTES=1000 "$gw" check "$m/tiny" | grep -q '^tiny skip memory ' || fail "memory"
AGENT_GATEWAY_PLATFORM=riscv64-linux "$gw" check "$m/tiny" | grep -q '^tiny skip platform ' || fail "platform"
if "$gw" check 2>/dev/null; then fail "check with no model accepted"; fi
if AGENT_GATEWAY_MEMORY_BYTES=lots "$gw" check "$m/tiny" >/dev/null 2>bad.err; then fail "check took a bad memory override"; fi
grep -q 'AGENT_GATEWAY_MEMORY_BYTES is .lots., not a whole number' bad.err || fail "bad memory override: $(cat bad.err)"
if AGENT_GATEWAY_MEMORY_BYTES=lots "$gw" serve "$m" >bad.out 2>/dev/null; then fail "serve took a bad memory override"; fi
grep -q '^error other AGENT_GATEWAY_MEMORY_BYTES' bad.out || fail "bad memory override: $(cat bad.out)"

# --- serve -----------------------------------------------------------
port=$(free_port)
url=http://127.0.0.1:$port
# The models dir from the environment.
AGENT_STACKS_MODELS_DIR=$m:$m2 "$gw" serve --listen "127.0.0.1:$port" >serve.out 2>serve.err &
pid=$!
stop() { kill "$pid" 2>/dev/null || true; }
trap stop EXIT
for _ in $(seq 600); do
  [ -s serve.out ] && break
  kill -0 "$pid" 2>/dev/null || break
  sleep 0.1
done
[ "$(cat serve.out)" = ready ] || fail "serve did not print ready: $(cat serve.out) $(tail -20 serve.err)"
grep -q 'skip format' serve.err || fail "serve did not warn about the skipped mlx model"
grep -q "tiny in $m2/tiny-again is already served" serve.err || fail "serve did not warn about the duplicate id"

# Ollama lists a model by its name and tag; the ID alone names it in a
# request.
served() { curl -fsS "$url/v1/models" | jq -c '[.data[].id] | sort'; }
[ "$(served)" = '["noid:latest","second:latest","tiny-hf:latest","tiny:latest"]' ] || fail "served $(served)"
# The weights are linked into Ollama's store, not copied.
store=$(find "$TMPDIR" -maxdepth 4 -type d -name blobs -path '*/ollama/*' | head -1)
[ -n "$store" ] || fail "no Ollama store under $TMPDIR"
[ -L "$store/sha256-$sha" ] || fail "the weights are not linked into the store: $(ls -l "$store")"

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
# A web page in a browser sends its Origin: Ollama refuses one it does
# not allow, and says nothing it may read. Agents send none.
for path in /v1/models /v1/chat/completions; do
  code=$(curl -sS -o cors.body -D cors.headers -w '%{http_code}' -H 'Origin: https://evil.example' \
    -H 'content-type: application/json' "$url$path" \
    -d '{"model":"tiny","messages":[{"role":"user","content":"hi"}],"max_tokens":1}')
  if grep -qi '^access-control-allow-origin' cors.headers; then fail "CORS: $path allows $(grep -i '^access-control-allow-origin' cors.headers)"; fi
  case $code in 2*) fail "CORS: $path served a cross-origin request ($code)" ;; esac
done

# --- status ----------------------------------------------------------
"$gw" status --url "$url/v1" >status.json
jq -e '.models | length == 4' status.json >/dev/null || fail "status: $(cat status.json)"
# Loaded: the window Ollama runs it with, model.json's contextLength.
jq -e '.models[] | select(.id == "tiny:latest") | .loaded == true and .contextLength == 1024' status.json >/dev/null ||
  fail "status of the loaded model: $(cat status.json)"
# Not loaded, and no window set: Ollama picks one when it loads it, so
# none is said.
jq -e '.models[] | select(.id == "tiny-hf:latest") | .loaded == false and .contextLength == null' status.json >/dev/null ||
  fail "status of the unloaded model: $(cat status.json)"
# A carried model has no path: only a borrowed one does.
jq -e '[.models[] | keys] | all(. == ["contextLength", "id", "loaded"])' status.json >/dev/null ||
  fail "status shape: $(cat status.json)"
"$gw" status --url "$url" | jq -e '.models | length == 4' >/dev/null || fail "status without /v1"

# --- SIGHUP re-reads the models dirs ---------------------------------
# A model added, one removed, and one whose model.json has a field of
# the wrong type, which is skipped with a warning and does not stop the
# reload.
mk late '{"schemaVersion":1,"id":"late","layout":"plain","format":"gguf","entry":"files/stories.gguf"}'
mkdir -p "$m/late/files" && ln -s "$gguf" "$m/late/files/stories.gguf"
mk late-bad '{"schemaVersion":1,"id":"late-bad","layout":"plain","format":"gguf","entry":"files/stories.gguf","files":[{"path":7}]}'
rm -r "$m2/second"
# late's weights are those of models already served. Ollama reads a
# GGUF's header to create a model from it, and the gateway hands it a
# stand-in of the header alone at the blob's path: a model served from
# that blob would load the stand-in. So the blob a manifest uses is
# left as it is, and late is the copy of a served model with the same
# blobs and settings. late-ctx, with other settings, has none to copy:
# it is not created, and a restart serves it.
mk late-ctx '{"schemaVersion":1,"id":"late-ctx","layout":"plain","format":"gguf","entry":"files/stories.gguf","config":{"contextLength":512}}'
mkdir -p "$m/late-ctx/files" && ln -s "$gguf" "$m/late-ctx/files/stories.gguf"
inode() { python3 -c 'import os, sys; print(os.lstat(sys.argv[1]).st_ino)' "$store/sha256-$sha"; }
before=$(inode)
kill -HUP "$pid"
for _ in $(seq 100); do grep -q 'reloaded: ' serve.err && break; sleep 0.1; done
after='["late:latest","noid:latest","tiny-hf:latest","tiny:latest"]'
[ "$(served)" = "$after" ] || fail "after SIGHUP: $(served) $(tail -5 serve.err)"
grep -q 'late-bad skip model-json' serve.err || fail "reload did not warn about late-bad: $(tail -5 serve.err)"
[ "$(inode)" = "$before" ] || fail "reload swapped the blob served models load"
[ -L "$store/sha256-$sha" ] || fail "the served blob is no longer a link: $(ls -l "$store")"
grep -q 'late-ctx: .*restart the gateway' serve.err || fail "reload did not warn about late-ctx: $(tail -5 serve.err)"
curl -fsS "$url/v1/chat/completions" -H 'content-type: application/json' \
  -d '{"model":"late","messages":[{"role":"user","content":"Once upon a time"}],"max_tokens":8}' >late.json ||
  fail "chat with late: $(tail -20 serve.err)"
# A reload that fails warns and keeps serving what it served.
if [ "$(id -u)" != 0 ]; then
  chmod 000 "$m2"
  kill -HUP "$pid"
  for _ in $(seq 100); do grep -q 'reload failed' serve.err && break; sleep 0.1; done
  chmod 755 "$m2"
  grep -q 'warning: reload failed' serve.err || fail "no reload warning: $(tail -5 serve.err)"
  kill -0 "$pid" 2>/dev/null || fail "serve exited when a reload failed: $(tail -5 serve.err)"
  [ "$(served)" = "$after" ] || fail "after a failed reload: $(served) $(tail -5 serve.err)"
fi

# --- a taken address -------------------------------------------------
if "$gw" serve --listen "127.0.0.1:$port" "$m" >taken.out 2>/dev/null; then fail "served on a taken port"; fi
grep -q '^error address ' taken.out || fail "taken port: $(cat taken.out)"
[ "$(wc -l <taken.out)" -eq 1 ] || fail "taken port: more than one line"

# --- SIGTERM stops everything ----------------------------------------
kill -TERM "$pid"
for _ in $(seq 100); do kill -0 "$pid" 2>/dev/null || break; sleep 0.1; done
if kill -0 "$pid" 2>/dev/null; then fail "serve still running after SIGTERM"; fi
trap - EXIT
[ "$(cat serve.out)" = ready ] || fail "stdout holds more than ready: $(cat serve.out)"
if curl -fsS "$url/api/version" >/dev/null 2>&1; then fail "Ollama still answering after SIGTERM"; fi
# The store it wrote (links, manifests) is gone, and the user's own
# ~/.ollama was never touched.
if [ -n "$(ls -A "$TMPDIR")" ]; then fail "state left in $TMPDIR: $(ls -A "$TMPDIR")"; fi
if [ -e "$HOME/.ollama" ]; then fail "serve wrote $HOME/.ollama"; fi

# --- borrowed: the Hugging Face cache, nothing carried ----------------
# What `hf download` leaves: refs/main names a snapshot of links to
# blobs, an LFS blob named by its sha256. Each GGUF whose name ends in a
# quantisation is imported as <owner>/<repo>:<QUANT>, as
# agent-gateway-llama-cpp names it; not the MLX repository beside it.
hub=$root/borrowed/hub
commit=0123456789abcdef0123456789abcdef01234567
cached() { # <repo dir> <file name> <target> [<blob name>]
  mkdir -p "$hub/$1/blobs" "$hub/$1/refs" "$hub/$1/snapshots/$commit"
  ln -s "$3" "$hub/$1/blobs/${4:-$2.blob}"
  ln -s "../../blobs/${4:-$2.blob}" "$hub/$1/snapshots/$commit/$2"
  echo "$commit" >"$hub/$1/refs/main"
}
cached models--o--stories-GGUF stories-F32.gguf "$gguf" "$sha"
echo '{}' >"$root/config.json"
cached models--o--stories-mlx config.json "$root/config.json"
cached models--o--stories-mlx model.safetensors "$gguf"
port=$(free_port)
url=http://127.0.0.1:$port
# In a Flox environment that is not a stack: it carries no models,
# which is said quietly.
mkdir -p "$root/plain-env"
env HF_HUB_CACHE="$hub" FLOX_ENV="$root/plain-env" \
  "$gw" serve --listen "127.0.0.1:$port" >borrowed.out 2>borrowed.err &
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
[ "$(served)" = '["o/stories-GGUF:F32"]' ] || fail "borrowed: served $(served)"
# Its digest is the name of the repository's blob, even when that blob
# links on to a file named otherwise (here, the Nix store): no hashing.
if grep -q 'hashing .*stories-F32.gguf' borrowed.err; then fail "hashed a blob the cache names by its digest"; fi
curl -fsS "$url/v1/chat/completions" -H 'content-type: application/json' \
  -d '{"model":"o/stories-GGUF:F32","messages":[{"role":"user","content":"Once upon a time"}],"max_tokens":8}' >bchat.json ||
  fail "borrowed chat: $(tail -20 borrowed.err)"
jq -e '.choices[0].message | has("content")' bchat.json >/dev/null || fail "borrowed chat: $(cat bchat.json)"
# status names the file in the cache a borrowed model is read from.
HF_HUB_CACHE="$hub" "$gw" status --url "$url" >bstatus.json
jq -e --arg p "$hub/models--o--stories-GGUF/snapshots/$commit/stories-F32.gguf" \
  '.models == [{"id": "o/stories-GGUF:F32", "loaded": true, "contextLength": 2048, "path": $p}]' bstatus.json >/dev/null ||
  fail "status of a loaded borrowed model: $(cat bstatus.json)"
# One downloaded while it runs, its blob not named by a digest, is
# imported after SIGHUP.
cached models--o--later-GGUF later-Q8_0.gguf "$gguf"
kill -HUP "$pid"
for _ in $(seq 100); do grep -q 'reloaded: ' borrowed.err && break; sleep 0.1; done
[ "$(served)" = '["o/later-GGUF:Q8_0","o/stories-GGUF:F32"]' ] || fail "borrowed after SIGHUP: $(served)"
grep -q 'hashing .*later-Q8_0.gguf' borrowed.err || fail "did not hash a blob not named by a digest"
HF_HUB_CACHE="$hub" "$gw" status --url "$url" >bstatus.json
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
trap - EXIT

# --- an Ollama the gateway did not start ------------------------------
# The user's own (Ollama.app on :11434, say): status asks it as it asks
# the gateway's, with the model its user created.
port=$(free_port)
url=http://127.0.0.1:$port
mkdir -p "$root/own/home"
env HOME="$root/own/home" OLLAMA_MODELS="$root/own/models" OLLAMA_HOST="127.0.0.1:$port" \
  "$ollama" serve >own.log 2>&1 &
pid=$!
trap stop EXIT
for _ in $(seq 300); do curl -fsS "$url/api/version" >/dev/null 2>&1 && break; sleep 0.1; done
curl -fsS -X POST --data-binary "@$gguf" "$url/api/blobs/sha256:$sha" >/dev/null || fail "own Ollama: blob: $(tail -5 own.log)"
curl -fsS "$url/api/create" -d '{"model":"mine","files":{"stories.gguf":"sha256:'"$sha"'"},"stream":false}' >/dev/null ||
  fail "own Ollama: create: $(tail -5 own.log)"
"$gw" status --url "$url/v1" >ostatus.json
jq -e '.models == [{"id": "mine:latest", "loaded": false, "contextLength": null}]' ostatus.json >/dev/null ||
  fail "status of an Ollama the gateway did not start: $(cat ostatus.json)"
curl -fsS "$url/v1/chat/completions" -H 'content-type: application/json' \
  -d '{"model":"mine","messages":[{"role":"user","content":"hi"}],"max_tokens":2}' >/dev/null || fail "own Ollama: chat"
"$gw" status --url "$url/v1" >ostatus.json
jq -e '.models[0] | .loaded == true and (.contextLength | type == "number" and . > 0)' ostatus.json >/dev/null ||
  fail "status of a loaded model in an Ollama the gateway did not start: $(cat ostatus.json)"
kill -TERM "$pid"
wait "$pid" 2>/dev/null || true
trap - EXIT
echo "agent-gateway-ollama: contract OK"
