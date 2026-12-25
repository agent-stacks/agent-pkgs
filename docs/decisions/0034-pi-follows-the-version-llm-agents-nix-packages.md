# 0034. pi follows the version llm-agents.nix packages

Date: 2026-12-23

Status: Proposed

Supersedes how the tag moves in
[0033](0033-pi-is-built-from-its-git-tag-with-agent-stacks-patches.md).
The rest of that record stands: pi is still built from its git tag
with agent-stacks' patches.

## Context

ADR 0033 pins pi to a release tag that moves only when someone edits
it in a reviewed pull request. pi releases about twice a week, so the
pin falls behind unless someone remembers to bump it. The inventory
report then shows pi behind, while every other package in the
llm-agents set follows llm-agents.nix's daily updates without anyone
acting.

llm-agents.nix already decides which pi version the set should have,
in `packages/pi/hashes.json`. It records the version and the hash of
the npm tarball, not of the git tag we build from. Hydra evaluates
in pure mode, which refuses a fetch without a hash, so Nix cannot turn
llm-agents.nix's version into our source by itself.

Most bumps leave the patches applying as they are. Some don't: for
1.11.0, two of the five needed rewriting by hand, because the code
around them moved.

The options:

- **Keep the reviewed bump**, as ADR 0033 has it. pi stays behind
  between bumps, and nothing says when a bump is due.
- **A pull request per new version**, opened by a script that applies
  the patches and builds pi first. pi still waits for a review, and
  the script repeats work Hydra does anyway.
- **Move the tag with the hourly lock update** to llm-agents.nix's
  version, and let Hydra report a patch that no longer applies.

## Decision

We will move `pi-src` to the version llm-agents.nix packages, in the
hourly `update-flake-lock.yml` run.

- After `nix flake update`, the run reads `version` from the locked
  llm-agents.nix's `packages/pi/hashes.json`. When it differs from the
  tag in `flake.nix`, the run rewrites the tag to `v<version>`, sets
  `patchLevel` in `overlays/pi/package.nix` back to 1, and runs `nix
  flake update pi-src`. The three files land in the same commit as the
  rest of the lock update.
- Nothing builds pi before that commit lands. A patch that no longer
  applies or builds fails pi on Hydra, and Sentry reports it.
- Someone then rebases the patches by hand, as
  [reference/pi.md](../reference/pi.md) describes, in a pull request
  that keeps the tag the lock update chose.

## Consequences

- `+` pi follows llm-agents.nix like every other package in the set,
  and no one has to notice that a bump is due.
- `+` The lock update stays one workflow, and pi needs no update
  script of its own.
- `-` A release that breaks a patch lands on main broken. Until the
  patches are rebased, Hydra fails pi and every plugin whose pi
  package is checked against it (`piForCheck`), and the catalog keeps
  their last good versions.
- `-` A patch that applies and builds but changes meaning is caught
  only by the install check, as before; no one reads pi's changelog
  before a bump lands.
- `-` llm-agents.nix's version must also be a tag in pi's repository,
  `v<version>`. A version with no such tag fails `nix flake update
  pi-src`, and the lock update with it.

---

Supersedes part of
[0033](0033-pi-is-built-from-its-git-tag-with-agent-stacks-patches.md).
