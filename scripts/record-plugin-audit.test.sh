#!/usr/bin/env bash
# Runs record-plugin-audit.sh against a stub agent-stacks and a stub
# skillspector, so the gate needs no network, no SkillSpector and no
# built plugin. Usage: record-plugin-audit.test.sh <path to the script>
set -uo pipefail

script="$(cd "$(dirname "$1")" && pwd)/$(basename "$1")"
root="$(mktemp -d)"
trap 'rm -rf "$root"' EXIT

mkdir -p "$root/bin" "$root/pkgs/agent-plugin-demo" \
  "$root/built/share/agent-plugins/demo"
echo '{}' > "$root/built/share/agent-plugins/demo/plugin.json"

# The shebang is bash's absolute path: the Linux nix sandbox has no
# /usr/bin/env. The stub prints STUB_OUT on stdout, STUB_ERR on
# stderr, and exits STUB_EXIT; --version prints STUB_VERSION, and
# `audit --help` prints STUB_HELP on stderr and exits 2, as an
# agent-stacks before 0.10.0 does. An audit's arguments are written
# to STUB_ARGV. Each audit adds one to the count in STUB_COUNT; while
# that count is at most STUB_OSV_DOWN, the audit fails as the CLI does
# when api.osv.dev does not answer. The sleep stub records its
# argument in $root/sleeps and returns at once.
{ echo "#!$(command -v bash)"; cat <<'STUB'
if [ "${1:-}" = --version ]; then echo "${STUB_VERSION:-1.0.0}"; exit 0; fi
if [ "${1:-}" = audit ] && [ "${2:-}" = --help ]; then printf '%s' "${STUB_HELP:-}" >&2; exit 2; fi
echo "$*" > "${STUB_ARGV:-/dev/null}"
if [ -n "${STUB_COUNT:-}" ]; then
  n=$(( $(cat "$STUB_COUNT" 2> /dev/null || echo 0) + 1 ))
  echo "$n" > "$STUB_COUNT"
  if [ "$n" -le "${STUB_OSV_DOWN:-0}" ]; then
    printf 'ERROR: cannot audit ./result: api.osv.dev is unreachable\n  needs network access\n' >&2
    exit 3
  fi
fi
[ -e ./result/plugin.json ] || { echo "stub: ./result is not the plugin" >&2; exit 9; }
printf '%s' "${STUB_OUT:-}"
printf '%s' "${STUB_ERR:-}" >&2
exit "${STUB_EXIT:-0}"
STUB
} > "$root/bin/agent-stacks"
{ echo "#!$(command -v bash)"; echo 'echo "SkillSpector v2.12.0"'; } > "$root/bin/skillspector"
{ echo "#!$(command -v bash)"; echo "echo \"\$1\" >> '$root/sleeps'"; } > "$root/bin/sleep"
chmod +x "$root/bin/agent-stacks" "$root/bin/skillspector" "$root/bin/sleep"

failures=0
fail() { echo "FAIL [$case_name]: $*"; failures=$((failures + 1)); }

dest="$root/pkgs/agent-plugin-demo/audit.json"

# run_case <name> [VAR=value ...]. Leaves $out and $rc.
run_case() {
  case_name="$1"; shift
  rm -f "$root/count" "$root/sleeps"
  out=$(cd "$root" && env -u AGENT_STACKS_BIN -u SKILLSPECTOR_BIN -u AUDIT_OSV_RETRY_DELAYS -u AUDIT_OSV_DOWN_FILE \
    PATH="$root/bin:$PATH" STUB_COUNT="$root/count" "$@" \
    bash "$script" agent-plugin-demo built pkgs 2>&1)
  rc=$?
}

result() { # <score> <checkedAt> <dir>
  printf '{"target":"./result","plugins":[{"name":"demo","dir":"%s","score":%s}],"score":%s,"status":"caution","tool":{"name":"skillspector","version":"2.12.0","mode":"static","osv":{"live":true,"checkedAt":"%s"}}}' \
    "$3" "$1" "$1" "$2"
}

run_case "first run writes" STUB_OUT="$(result 51 2026-10-16T00:00:00Z /nix/store/a)"
[ "$rc" = 0 ] || fail "exit $rc: $out"
[[ "$out" == "agent-plugin-demo: new (51 caution)" ]] || fail "printed: $out"
[ "$(jq .score "$dest")" = 51 ] || fail "score not written"
[ "$(jq -r .agentStacks.version "$dest")" = 1.0.0 ] || fail "agentStacks.version not written"

cp "$dest" "$root/before"
run_case "only run fields differ" STUB_OUT="$(result 51 2026-10-17T03:00:00Z /nix/store/b)"
[[ "$out" == *": unchanged "* ]] || fail "printed: $out"
cmp -s "$dest" "$root/before" || fail "file was rewritten"

run_case "agent-stacks version differs" STUB_VERSION=1.1.0 \
  STUB_OUT="$(result 51 2026-10-17T03:00:00Z /nix/store/b)"
[[ "$out" == *": changed (51 caution)" ]] || fail "printed: $out"
[ "$(jq -r .agentStacks.version "$dest")" = 1.1.0 ] || fail "version not rewritten"

run_case "score differs" STUB_OUT="$(result 18 2026-10-17T03:00:00Z /nix/store/b)" STUB_EXIT=1
[ "$rc" = 0 ] || fail "exit 1 from audit is a result, got $rc"
[[ "$out" == *": changed (18 caution)" ]] || fail "printed: $out"
[ "$(jq -r .tool.osv.checkedAt "$dest")" = 2026-10-17T03:00:00Z ] || fail "not rewritten"

run_case "could not audit" STUB_EXIT=3 \
  STUB_ERR=$'ERROR: cannot audit ./result: nothing to audit\n  a hint\n'
[ "$rc" = 0 ] || fail "exit $rc: $out"
[[ "$out" == *": changed (could not audit)" ]] || fail "printed: $out"
jq -e '.audited == false and .score == null and .reason == "nothing to audit"
  and .hints == ["a hint"] and .tool.version == "2.12.0"' "$dest" > /dev/null \
  || fail "record: $(cat "$dest")"

run_case "not an agent plugin is the plugin's" STUB_EXIT=3 \
  STUB_ERR="ERROR: cannot audit ./result: not an agent plugin: skills: no skill"
[ "$rc" = 0 ] || fail "exit $rc: $out"
jq -e '.audited == false and .reason == "not an agent plugin: skills: no skill"
  and .agentStacks.version == "1.0.0"' "$dest" > /dev/null || fail "record: $(cat "$dest")"

cp "$dest" "$root/before"
for reason in "api.osv.dev is unreachable" "skillspector is not on PATH" \
  "skillspector timed out scanning skills/x" "skillspector could not scan skills/x" \
  "some error nobody foresaw" interrupted; do
  run_case "runner fault: $reason" STUB_EXIT=3 STUB_ERR="ERROR: cannot audit ./result: $reason"
  [ "$rc" = 2 ] || fail "exit $rc, want 2"
  cmp -s "$dest" "$root/before" || fail "file was written"
  # Only osv.dev being unreachable is retried: three times by default.
  want=1; [ "$reason" = "api.osv.dev is unreachable" ] && want=4
  [ "$(cat "$root/count")" = "$want" ] || fail "audited $(cat "$root/count") time(s), want $want"
done

run_case "osv.dev down past the retries" STUB_OSV_DOWN=99
[ "$rc" = 2 ] || fail "exit $rc, want 2"
[ "$(cat "$root/count")" = 4 ] || fail "audited $(cat "$root/count") time(s), want 4"
[ "$(tr '\n' ' ' < "$root/sleeps")" = "10 30 60 " ] || fail "waited: $(cat "$root/sleeps")"
[[ "$out" == *"not the plugin's result: api.osv.dev is unreachable"* ]] || fail "printed: $out"
cmp -s "$dest" "$root/before" || fail "file was written"

run_case "AUDIT_OSV_RETRY_DELAYS empty: no retry" STUB_OSV_DOWN=1 AUDIT_OSV_RETRY_DELAYS=
[ "$rc" = 2 ] || fail "exit $rc, want 2"
[ "$(cat "$root/count")" = 1 ] || fail "audited $(cat "$root/count") time(s), want 1"
[ ! -e "$root/sleeps" ] || fail "waited: $(cat "$root/sleeps")"

# Once one package of a shard gives up on osv.dev, the next tries once.
rm -f "$root/osv-down"
run_case "osv.dev given up: marked" STUB_OSV_DOWN=99 AUDIT_OSV_DOWN_FILE="$root/osv-down"
[ "$rc" = 2 ] || fail "exit $rc, want 2"
[ "$(cat "$root/count")" = 4 ] || fail "audited $(cat "$root/count") time(s), want 4"
[ -e "$root/osv-down" ] || fail "no mark left"
run_case "osv.dev marked down: one try, no wait" STUB_OSV_DOWN=99 AUDIT_OSV_DOWN_FILE="$root/osv-down"
[ "$rc" = 2 ] || fail "exit $rc, want 2"
[ "$(cat "$root/count")" = 1 ] || fail "audited $(cat "$root/count") time(s), want 1"
[ ! -e "$root/sleeps" ] || fail "waited: $(cat "$root/sleeps")"
rm -f "$root/osv-down"
run_case "another fault leaves no mark" STUB_EXIT=3 AUDIT_OSV_DOWN_FILE="$root/osv-down" \
  STUB_ERR="ERROR: cannot audit ./result: skillspector is not on PATH"
[ "$rc" = 2 ] || fail "exit $rc, want 2"
[ ! -e "$root/osv-down" ] || fail "marked osv.dev down"

run_case "interrupted" STUB_EXIT=130 STUB_ERR="ERROR: cannot audit ./result: interrupted"
[ "$rc" = 2 ] || fail "exit $rc, want 2"
cmp -s "$dest" "$root/before" || fail "file was written"

run_case "usage error" STUB_EXIT=2 STUB_ERR="ERROR: usage"
[ "$rc" = 2 ] || fail "exit $rc, want 2"

run_case "unreadable result" STUB_OUT="not json"
[ "$rc" = 2 ] || fail "exit $rc, want 2"
cmp -s "$dest" "$root/before" || fail "file was written"

# Last, with the next, since each writes a result.
run_case "an osv.dev blip is retried" STUB_OSV_DOWN=2 AUDIT_OSV_RETRY_DELAYS="1 2 3" \
  STUB_OUT="$(result 42 2026-10-18T00:00:00Z /nix/store/c)"
[ "$rc" = 0 ] || fail "exit $rc: $out"
[[ "$out" == *"api.osv.dev is unreachable; retrying in 1s"* ]] || fail "printed: $out"
[[ "$out" == *": changed (42 caution)" ]] || fail "printed: $out"
[ "$(cat "$root/count")" = 3 ] || fail "audited $(cat "$root/count") time(s), want 3"
[ "$(tr '\n' ' ' < "$root/sleeps")" = "1 2 " ] || fail "waited: $(cat "$root/sleeps")"
[ "$(jq .score "$dest")" = 42 ] || fail "score not written"

# Which arguments reach the CLI.
run_case "an older CLI gets no --scan-timeout" STUB_ARGV="$root/argv" STUB_OUT="$(result 51 2026-10-17T03:00:00Z /nix/store/b)"
[ "$rc" = 0 ] || fail "exit $rc: $out"
[ "$(cat "$root/argv")" = "audit ./result --json" ] || fail "argv: $(cat "$root/argv")"

help=$'Usage of audit:\n  -scan-timeout duration\n    \tstop a component\'s scan after this long\n'
run_case "a CLI with --scan-timeout gets 20m" STUB_ARGV="$root/argv" STUB_HELP="$help" \
  STUB_OUT="$(result 51 2026-10-17T03:00:00Z /nix/store/b)"
[ "$rc" = 0 ] || fail "exit $rc: $out"
[ "$(cat "$root/argv")" = "audit ./result --json --scan-timeout 20m" ] || fail "argv: $(cat "$root/argv")"

run_case "AUDIT_SCAN_TIMEOUT overrides it" STUB_ARGV="$root/argv" STUB_HELP="$help" AUDIT_SCAN_TIMEOUT=45m \
  STUB_OUT="$(result 51 2026-10-17T03:00:00Z /nix/store/b)"
[ "$(cat "$root/argv")" = "audit ./result --json --scan-timeout 45m" ] || fail "argv: $(cat "$root/argv")"

if [ "$failures" -gt 0 ]; then
  echo "$failures failure(s)"
  exit 1
fi
echo "record-plugin-audit: all cases pass"
