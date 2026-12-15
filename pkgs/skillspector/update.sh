#!/usr/bin/env bash
# Moves pkgs/skillspector to SkillSpector's newest release.
#
#   nix shell --inputs-from . nixpkgs#python313 nixpkgs#curl \
#     -c pkgs/skillspector/update.sh [--relock | TAG]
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
# source.json pins SkillSpector: the release tag, its revision and the
# NAR hash of its tree, which default.nix fetches at evaluation. The
# newest release is the highest vX.Y.Z among NVIDIA/SkillSpector's
# GitHub releases that are neither drafts nor pre-releases. Moving
# resolves the tag with `nix flake prefetch` and rewrites source.json.
# Given a TAG instead, by hand, it moves to that tag.
#
# --relock does nothing: the package builds from the uv.lock upstream
# ships at the tag, so its dependencies move only with a release.
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source_json="$here/source.json"

if [ "${1:-}" = --relock ]; then
  echo "pkgs/skillspector: --relock is not supported; its uv.lock is upstream's"
  exit 0
fi

read -r owner repo current < <(python3 -c '
import json, sys
s = json.load(open(sys.argv[1]))
print(s["owner"], s["repo"], s["tag"])
' "$source_json")

# Authenticated when a token is set, for the 5000/hr API limit rather
# than the shared anonymous 60/hr. Conditional: an empty Bearer value
# is refused.
auth=()
if [ -n "${GITHUB_TOKEN:-}" ]; then
  auth=(-H "Authorization: Bearer $GITHUB_TOKEN")
fi

tag="${1:-}"
if [ -z "$tag" ]; then
  # The first page, newest first, is enough: a release is never more
  # than a hundred releases behind the newest.
  tag="$(curl -sSfL ${auth[@]+"${auth[@]}"} \
    "https://api.github.com/repos/$owner/$repo/releases?per_page=100" |
    python3 -c '
import json, re, sys
tags = [
    r["tag_name"] for r in json.load(sys.stdin)
    if not r["draft"] and not r["prerelease"]
    and re.fullmatch(r"v\d+(\.\d+)*", r["tag_name"])
]
if not tags:
    sys.exit("update.sh: SkillSpector lists no release tagged vX.Y.Z")
print(max(tags, key=lambda t: tuple(int(p) for p in t[1:].split("."))))
')"
  if [ "$tag" = "$current" ]; then
    echo "pkgs/skillspector: already at SkillSpector's newest release, $tag"
    exit 0
  fi
fi
case "$tag" in
  v*) ;;
  *) echo "update.sh: tag '$tag' does not start with v" >&2; exit 1 ;;
esac
echo "pkgs/skillspector: $current -> $tag"

# The tag's commit and the NAR hash of its tree: the hash
# builtins.fetchTarball checks in default.nix.
prefetch="$(nix flake prefetch --json "github:$owner/$repo/$tag")"

python3 - "$source_json" "$tag" "$prefetch" <<'EOF'
import json, sys

path, tag, prefetch = sys.argv[1], sys.argv[2], json.loads(sys.argv[3])
with open(path) as f:
    source = json.load(f)
source["tag"] = tag
source["rev"] = prefetch["locked"]["rev"]
source["narHash"] = prefetch["hash"]
with open(path, "w") as f:
    json.dump(source, f, indent=2)
    f.write("\n")
EOF
echo "pkgs/skillspector: SkillSpector $tag pinned; build it with nix build .#skillspector"
