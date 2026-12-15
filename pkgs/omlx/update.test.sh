#!/usr/bin/env bash
# Runs update.sh against a stub curl and a stub uv, so the gate needs
# no network and locks nothing. Usage: update.test.sh <path to the
# script>
set -uo pipefail

script="$1"
root="$(mktemp -d)"
trap 'rm -rf "$root"' EXIT

mkdir -p "$root/bin"

# The shebang is bash's absolute path: the Linux nix sandbox has no
# /usr/bin/env. curl prints STUB_RELEASES for the releases API and
# STUB_UPSTREAM for oMLX's pyproject.toml, to stdout or to -o's file,
# and appends each URL to STUB_URLS. uv appends its arguments to
# STUB_UV.
{ echo "#!$(command -v bash)"; cat <<'STUB'
out=""
url=""
while [ $# -gt 0 ]; do
  case "$1" in
    -o) out="$2"; shift 2 ;;
    -H) shift 2 ;;
    -*) shift ;;
    *) url="$1"; shift ;;
  esac
done
echo "$url" >> "$STUB_URLS"
case "$url" in
  https://api.github.com/*) src="$STUB_RELEASES" ;;
  https://raw.githubusercontent.com/*) src="$STUB_UPSTREAM" ;;
  *) echo "stub curl: unexpected $url" >&2; exit 22 ;;
esac
if [ -n "$out" ]; then cat "$src" > "$out"; else cat "$src"; fi
STUB
} > "$root/bin/curl"
{ echo "#!$(command -v bash)"; cat <<'STUB'
echo "$*" >> "$STUB_UV"
STUB
} > "$root/bin/uv"
chmod +x "$root/bin/curl" "$root/bin/uv"

export PATH="$root/bin:$PATH"
export STUB_URLS="$root/urls" STUB_UV="$root/uv-calls"
export STUB_RELEASES="$root/releases.json" STUB_UPSTREAM="$root/upstream.toml"
unset GITHUB_TOKEN

# GitHub lists releases newest first. v0.8.6rc1 is not flagged as a
# pre-release upstream, which is why the tag itself is read too.
cat > "$STUB_RELEASES" <<'JSON'
[
  {"tag_name": "v0.9.0", "draft": true, "prerelease": false},
  {"tag_name": "v0.8.6rc1", "draft": false, "prerelease": false},
  {"tag_name": "v0.8.6b1", "draft": false, "prerelease": true},
  {"tag_name": "v0.8.5", "draft": false, "prerelease": false},
  {"tag_name": "v0.8.5rc2", "draft": false, "prerelease": false},
  {"tag_name": "v0.8.10-hotfix", "draft": false, "prerelease": false},
  {"tag_name": "v0.8.4", "draft": false, "prerelease": false}
]
JSON

cat > "$STUB_UPSTREAM" <<'TOML'
[tool.uv]
override-dependencies = [
  "mlx==9.9.9",
  "mlx-lm @ git+https://github.com/ml-explore/mlx-lm@cafe",
]
TOML

pyproject_at() {
  cat <<TOML
[tool.uv]
override-dependencies = [
  # BEGIN upstream overrides
  # Copied by update.sh.
  "mlx==0.0.1",
  # END upstream overrides
  "setuptools>=83.0.0",
]

[tool.uv.sources]
omlx = { git = "https://github.com/jundot/omlx.git", tag = "$1" }
TOML
}

status=0
fail() { echo "FAIL: $*" >&2; status=1; }

# A fresh copy of the package directory, pinned at $1.
setup() {
  rm -rf "$root/pkg" "$STUB_URLS" "$STUB_UV"
  mkdir "$root/pkg"
  cp "$script" "$root/pkg/update.sh"
  pyproject_at "$1" > "$root/pkg/pyproject.toml"
  echo "lock at $1" > "$root/pkg/uv.lock"
  cp "$root/pkg/pyproject.toml" "$root/before.toml"
}

# Already at the newest release: nothing written, nothing locked.
setup v0.8.5
if ! out="$(bash "$root/pkg/update.sh" 2>&1)"; then
  fail "current: exited non-zero: $out"
fi
cmp -s "$root/pkg/pyproject.toml" "$root/before.toml" ||
  fail "current: pyproject.toml changed"
[ ! -e "$STUB_UV" ] || fail "current: uv ran: $(cat "$STUB_UV")"
grep -q 'raw.githubusercontent' "$STUB_URLS" &&
  fail "current: fetched upstream's pyproject.toml"
grep -q 'per_page=100' "$STUB_URLS" ||
  fail "current: did not list releases: $(cat "$STUB_URLS")"
grep -qF 'v0.8.5' <<<"$out" || fail "current: does not name the release: $out"

# Behind: moved to v0.8.5, never to the rc, the draft or the hotfix
# tag; overrides copied, the lock re-resolved.
setup v0.8.4
if ! out="$(bash "$root/pkg/update.sh" 2>&1)"; then
  fail "behind: exited non-zero: $out"
fi
grep -qF 'tag = "v0.8.5" }' "$root/pkg/pyproject.toml" ||
  fail "behind: not moved to v0.8.5: $(grep tag "$root/pkg/pyproject.toml")"
grep -q 'raw.githubusercontent.com/jundot/omlx/v0.8.5/pyproject.toml' "$STUB_URLS" ||
  fail "behind: upstream pyproject.toml not read at v0.8.5"
grep -qF '"mlx==9.9.9",' "$root/pkg/pyproject.toml" ||
  fail "behind: upstream overrides not copied"
grep -qF '"mlx==0.0.1"' "$root/pkg/pyproject.toml" &&
  fail "behind: old override kept"
grep -qF '# Copied by update.sh.' "$root/pkg/pyproject.toml" ||
  fail "behind: the block's comment was dropped"
grep -qF '"setuptools>=83.0.0",' "$root/pkg/pyproject.toml" ||
  fail "behind: local override dropped"
grep -qx 'lock --upgrade --python-preference only-system' "$STUB_UV" ||
  fail "behind: uv lock not run as expected: $(cat "$STUB_UV" 2>/dev/null)"

# An explicit tag re-locks even when it is the current one, so the
# transitive pins can be moved by hand.
setup v0.8.5
if ! out="$(bash "$root/pkg/update.sh" v0.8.5 2>&1)"; then
  fail "explicit: exited non-zero: $out"
fi
grep -q 'api.github.com' "$STUB_URLS" && fail "explicit: listed releases"
grep -qx 'lock --upgrade --python-preference only-system' "$STUB_UV" ||
  fail "explicit: uv lock not run"

# --relock: the pinned tag, re-locked, no release listed.
setup v0.8.4
if ! out="$(bash "$root/pkg/update.sh" --relock 2>&1)"; then
  fail "relock: exited non-zero: $out"
fi
[ -e "$STUB_URLS" ] && grep -q 'api.github.com' "$STUB_URLS" && fail "relock: listed releases"
grep -qF 'tag = "v0.8.4" }' "$root/pkg/pyproject.toml" ||
  fail "relock: the tag moved"
grep -q 'raw.githubusercontent.com/jundot/omlx/v0.8.4/pyproject.toml' "$STUB_URLS" ||
  fail "relock: upstream pyproject.toml not read at the pinned tag"
grep -qx 'lock --upgrade --python-preference only-system' "$STUB_UV" ||
  fail "relock: uv lock not run"

# No release that is a plain version: refused, nothing written.
setup v0.8.4
echo '[{"tag_name": "v0.8.6rc1", "draft": false, "prerelease": false}]' > "$STUB_RELEASES"
if bash "$root/pkg/update.sh" > /dev/null 2>&1; then
  fail "none: accepted a list with no release"
fi
cmp -s "$root/pkg/pyproject.toml" "$root/before.toml" ||
  fail "none: pyproject.toml changed"

[ "$status" -eq 0 ] && echo "update.sh: all cases pass"
exit "$status"
