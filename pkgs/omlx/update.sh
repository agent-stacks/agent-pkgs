#!/usr/bin/env bash
# Moves pkgs/omlx to oMLX's newest release, or re-locks it in place.
#
#   nix shell --inputs-from . nixpkgs#uv nixpkgs#python313 nixpkgs#curl \
#     -c pkgs/omlx/update.sh [--relock | TAG]
#
# The update.sh contract, which update-pkgs.yml runs every
# pkgs/*/update.sh by (docs/architecture/overview.md, "Package
# updates"):
#
#   update.sh           moves to the newest stable release, or exits 0
#                       having changed nothing when already there.
#   update.sh --relock  refreshes the dependencies at the current
#                       version; exits 0 having changed nothing when
#                       they are current.
#
# Here, the newest release is the highest vX.Y.Z among oMLX's GitHub
# releases that are neither drafts nor pre-releases. The tag is read as
# well as the flag, because upstream publishes release candidates
# (v0.8.6rc1) without flagging them, so GitHub's releases/latest can
# name one. Given a TAG instead, by hand, it moves to that tag. When it
# moves, and always for --relock or a TAG, it
#
#   1. points [tool.uv.sources] in pyproject.toml at the tag,
#   2. copies oMLX's own [tool.uv] override-dependencies at the tag
#      between the "upstream overrides" markers in pyproject.toml
#      (uv applies a project's overrides only when it is the project
#      being locked, so oMLX's git pins of mlx and mlx-lm are lost
#      unless repeated here), and
#   3. regenerates uv.lock with every dependency re-resolved, so
#      transitive pins move too.
#
# Then build: nix build .#omlx. Its version is the one uv.lock records
# for omlx, and uv2nix fetches every locked artifact by the hash
# uv.lock records, so there are no hashes to refresh by hand.
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
pyproject="$here/pyproject.toml"

# Authenticated when a token is set, for the 5000/hr API limit rather
# than the shared anonymous 60/hr. Conditional: an empty Bearer value
# is refused.
auth=()
if [ -n "${GITHUB_TOKEN:-}" ]; then
  auth=(-H "Authorization: Bearer $GITHUB_TOKEN")
fi

current="$(sed -n 's/^omlx = { git = "[^"]*", tag = "\([^"]*\)" }$/\1/p' "$pyproject")"
if [ -z "$current" ]; then
  echo "update.sh: no omlx source line in pyproject.toml" >&2
  exit 1
fi

tag="${1:-}"
if [ "$tag" = --relock ]; then
  tag="$current"
  echo "pkgs/omlx: re-locking at $tag"
elif [ -z "$tag" ]; then
  # The first page, newest first, is enough: a release is never more
  # than a hundred releases behind the newest.
  tag="$(curl -sSfL ${auth[@]+"${auth[@]}"} \
    "https://api.github.com/repos/jundot/omlx/releases?per_page=100" |
    python3 -c '
import json, re, sys
tags = [
    r["tag_name"] for r in json.load(sys.stdin)
    if not r["draft"] and not r["prerelease"]
    and re.fullmatch(r"v\d+(\.\d+)*", r["tag_name"])
]
if not tags:
    sys.exit("update.sh: oMLX lists no release tagged vX.Y.Z")
print(max(tags, key=lambda t: tuple(int(p) for p in t[1:].split("."))))
')"
  if [ "$tag" = "$current" ]; then
    echo "pkgs/omlx: already at oMLX's newest release, $tag"
    exit 0
  fi
  echo "pkgs/omlx: $current -> $tag"
fi
case "$tag" in
  v*) ;;
  *) echo "update.sh: tag '$tag' does not start with v" >&2; exit 1 ;;
esac

upstream="$(mktemp)"
trap 'rm -f "$upstream"' EXIT
curl -sSfL "https://raw.githubusercontent.com/jundot/omlx/$tag/pyproject.toml" -o "$upstream"

python3 - "$pyproject" "$upstream" "$tag" <<'EOF'
import re, sys, tomllib

path, upstream, tag = sys.argv[1:]
with open(upstream, "rb") as f:
    overrides = tomllib.load(f).get("tool", {}).get("uv", {}).get("override-dependencies", [])
with open(path) as f:
    text = f.read()

begin, end = "  # BEGIN upstream overrides\n", "  # END upstream overrides\n"
head, rest = text.split(begin, 1)
block, tail = rest.split(end, 1)
# The block's leading comment is kept; only the entries are replaced.
comment = "".join(l + "\n" for l in block.splitlines() if l.lstrip().startswith("#"))
entries = "".join(f'  "{o}",\n' for o in overrides)
text = head + begin + comment + entries + end + tail

text, n = re.subn(r'(omlx = \{ git = "[^"]+", tag = )"[^"]+"', rf'\1"{tag}"', text)
if n != 1:
    sys.exit("update.sh: no omlx source line in pyproject.toml")
with open(path, "w") as f:
    f.write(text)
EOF

cd "$here"
uv lock --upgrade --python-preference only-system
echo "pkgs/omlx: oMLX $tag locked; build it with nix build .#omlx"
