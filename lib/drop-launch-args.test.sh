#!/usr/bin/env bash
# drop_launch_args called directly, for what the sandboxes' contract
# tests cannot reach: a caller that names an unknown mode.
#
#   bash drop-launch-args.test.sh <path to drop-launch-args.sh>
set -euo pipefail

fail() {
  echo "FAIL: $*" >&2
  exit 1
}

# shellcheck source=/dev/null
source "$1"

if drop_launch_args plugin -p hi 2>err; then fail "took the unknown mode plugin"; fi
grep -q "unknown mode 'plugin'" err || fail "unknown mode not named: $(cat err)"

echo "drop-launch-args: OK"
