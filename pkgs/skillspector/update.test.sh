#!/usr/bin/env bash
# Runs update.sh against a stub curl and a stub nix, so the gate needs
# no network and locks nothing. Usage: update.test.sh <path to the
# script>
set -uo pipefail

script="$1"
root="$(mktemp -d)"
trap 'rm -rf "$root"' EXIT

mkdir -p "$root/bin"

# The shebang is bash's absolute path: the Linux nix sandbox has no
# /usr/bin/env. curl prints STUB_RELEASES and appends each URL to
# STUB_URLS. nix appends its arguments to STUB_NIX and answers
# `flake prefetch` as the real one does, with a revision and hash
# made from the tag.
{ echo "#!$(command -v bash)"; cat <<'STUB'
url=""
while [ $# -gt 0 ]; do
  case "$1" in
    -H) shift 2 ;;
    -*) shift ;;
    *) url="$1"; shift ;;
  esac
done
echo "$url" >> "$STUB_URLS"
case "$url" in
  https://api.github.com/repos/NVIDIA/SkillSpector/releases*) cat "$STUB_RELEASES" ;;
  *) echo "stub curl: unexpected $url" >&2; exit 22 ;;
esac
STUB
} > "$root/bin/curl"
{ echo "#!$(command -v bash)"; cat <<'STUB'
echo "$*" >> "$STUB_NIX"
ref="${*: -1}"
tag="${ref##*/}"
printf '{"hash": "sha256-%s=", "locked": {"owner": "NVIDIA", "repo": "SkillSpector", "rev": "rev-of-%s", "type": "github"}}\n' "$tag" "$tag"
STUB
} > "$root/bin/nix"
chmod +x "$root/bin/curl" "$root/bin/nix"

export PATH="$root/bin:$PATH"
export STUB_URLS="$root/urls" STUB_NIX="$root/nix-calls"
export STUB_RELEASES="$root/releases.json"
unset GITHUB_TOKEN

# GitHub lists releases newest first; v2.14.0rc1 is not flagged.
cat > "$STUB_RELEASES" <<'JSON'
[
  {"tag_name": "v3.0.0", "draft": true, "prerelease": false},
  {"tag_name": "v2.14.0rc1", "draft": false, "prerelease": false},
  {"tag_name": "v2.14.0", "draft": false, "prerelease": true},
  {"tag_name": "v2.13.10", "draft": false, "prerelease": false},
  {"tag_name": "v2.13.9", "draft": false, "prerelease": false},
  {"tag_name": "v2.12.0", "draft": false, "prerelease": false}
]
JSON

source_at() {
  cat <<JSON
{
  "owner": "NVIDIA",
  "repo": "SkillSpector",
  "tag": "$1",
  "rev": "rev-of-$1",
  "narHash": "sha256-$1="
}
JSON
}

status=0
fail() { echo "FAIL: $*" >&2; status=1; }

# A fresh package directory, pinned at $1.
setup() {
  rm -rf "$root/pkg" "$STUB_URLS" "$STUB_NIX"
  mkdir "$root/pkg"
  cp "$script" "$root/pkg/update.sh"
  source_at "$1" > "$root/pkg/source.json"
  cp "$root/pkg/source.json" "$root/before.json"
}
run() { bash "$root/pkg/update.sh" "$@" 2>&1; }

# Already at the newest release: nothing written, nothing locked.
# v2.13.10 is higher than v2.13.9, numerically.
setup v2.13.10
out="$(run)" || fail "current: exited non-zero: $out"
cmp -s "$root/pkg/source.json" "$root/before.json" || fail "current: source.json changed"
[ ! -e "$STUB_NIX" ] || fail "current: nix ran: $(cat "$STUB_NIX")"
grep -qF 'v2.13.10' <<<"$out" || fail "current: does not name the release: $out"

# Behind: moved to v2.13.10 only, with the revision and hash prefetch
# gave for that tag, and nothing else in source.json changed.
setup v2.12.0
out="$(run)" || fail "behind: exited non-zero: $out"
source_at v2.13.10 | cmp -s - "$root/pkg/source.json" ||
  fail "behind: source.json is not the v2.13.10 one: $(cat "$root/pkg/source.json")"
grep -qx "flake prefetch --json github:NVIDIA/SkillSpector/v2.13.10" "$STUB_NIX" ||
  fail "behind: the tag was not prefetched: $(cat "$STUB_NIX" 2>/dev/null)"

# --relock: not supported, changes nothing, exits 0.
setup v2.12.0
out="$(run --relock)" || fail "relock: exited non-zero: $out"
cmp -s "$root/pkg/source.json" "$root/before.json" || fail "relock: source.json changed"
[ ! -e "$STUB_NIX" ] || fail "relock: nix ran"
[ ! -e "$STUB_URLS" ] || fail "relock: listed releases"
grep -q 'not supported' <<<"$out" || fail "relock: does not say so: $out"

# No release that is a plain version: refused, nothing written.
setup v2.12.0
echo '[{"tag_name": "v2.14.0rc1", "draft": false, "prerelease": false}]' > "$STUB_RELEASES"
if run > /dev/null; then
  fail "none: accepted a list with no release"
fi
cmp -s "$root/pkg/source.json" "$root/before.json" || fail "none: source.json changed"

[ "$status" -eq 0 ] && echo "update.sh: all cases pass"
exit "$status"
