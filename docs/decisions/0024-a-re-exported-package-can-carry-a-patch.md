# 0024. A re-exported package can carry a patch

Date: 2026-10-22

Status: Proposed

## Context

ADR 0008 publishes the `llm-agents.nix` packages as upstream builds
them. agent-stacks hands codex an environment's plugins in
`CODEX_FLOX_PLUGIN_ROOT`, which upstream codex doesn't read.
agent-stacks ADR 0007 relies on `flox-fragments.patch` to add it, and
without the patch `agent-stacks doctor` reports codex as degraded.
floxenvs built its own patched codex, and could drop it only once this
set published one.

The options:

- **Package codex under `pkgs/`.** It would clash with the re-export,
  `nix flake check` would build it on GitHub runners, and we would own
  upstream's whole recipe.
- **Upstream.** The env var serves agent-stacks, not codex users. If
  upstream codex let one process name its own plugin folder, that part
  of the patch could go.
- **`overrideAttrs` on each package as it is re-exported.** The recipe
  and version still come from upstream; only the patch lives here. But
  the patch exists only in the re-export, so some checks read a
  different codex from the one published.
- **An overlay on the llm-agents set.** The same, except the patched
  package is in the set itself, so the re-export and every check see
  one codex. Later changes to the set have one place to go.

## Decision

We will patch packages with an overlay on the llm-agents set,
`overlays/llm-agents.nix`, applied after upstream's `shared-nixpkgs`
overlay. Each patch sits next to it. codex is the only package it
changes.

The re-export and the checks see the patched codex. Packages upstream
builds against codex don't (see Consequences).

A change every user of the package would want goes upstream instead.

## Consequences

- `+` The published codex passes `doctor`, so floxenvs dropped its
  recipe.
- `+` codex's version and recipe still track upstream.
- `-` codex no longer comes from `cache.numtide.com`. Hydra builds it
  on every bump.
- `-` `nix flake check` doesn't build the re-export (ADR 0008), so a
  patch that stops applying or compiling is caught only by Hydra,
  after the lock update merges. One that compiles but stops working is
  caught by nothing: `doctor` only looks for the env var's name in the
  binary.
- `-` If upstream renames or drops codex, the flake fails to evaluate
  and the lock update is blocked until the overlay is fixed.
- `-` `codex-acp`, `t3code`, `oh-my-codex` and `kandev` keep upstream's
  unpatched codex. Upstream builds them against codex from its own
  internal scope, which the overlay can't reach. If `llm-agents.nix`
  exposed that scope, for example so `overrideScope` works, the same
  overlay would patch codex for them too.
- `+` The patched codex keeps upstream's version. The catalog already
  holds several builds of one version (two of codex 0.163.0 per
  system on 2026-10-22), and resolving `agent-stacks/codex@0.163.0`
  returned the newest, so no version suffix is needed. A suffix would
  also fail upstream's `versionCheckHook`.
- `-` The patch no longer reads `CODEX_FLOX_SKILL_ROOTS`, which
  agent-stacks once set. Builds of codex 0.172.0 published after that
  change don't read it, while 0.171.0 and 0.170.0 still do.
- `-` Every catalog build of `flox/flox-agent` and
  `agent-stacks/agent-stacks` up to 0.10.0-204, the 0.9.0 builds and
  the 0.10.0 release among them, looks for `CODEX_FLOX_SKILL_ROOTS`.
  It reports this codex as unpatched and gives it no skills. Builds
  from 0.10.0-224 on, this set's pin among them, read the plugin root,
  so use one of those. A stack built with this set's `mkAgentStack`
  runs this set's agent-stacks by default. When its harness is this
  set's codex, the two come from one revision and match. Otherwise
  launch warns if the codex it runs does not read the plugin root.
- `-` Anything that sets `CODEX_FLOX_SKILL_ROOTS` itself and runs codex
  directly gets no skills, and no message. Run codex through launch
  instead, with the skills' package, such as
  `agent-stacks/agent-plugin-flox`, installed in the environment. Flox
  points users at `flox/flox-agent`, started as
  `flox-agent launch codex`. `agent-stacks/agent-stacks`, started as
  `agent-stacks launch codex`, is the same program under another name
  (agent-stacks ADR 0001) and works the same way. Codex then lists
  that package's skills as `<plugin>:<skill>`, such as `flox:floxify`.

## Amended 2026-11-23

The patch adds one env var. `CODEX_FLOX_PLUGIN_ROOT` names a folder
laid out as `<marketplace>/<plugin>/`. Codex loads a plugin with a
folder there from that folder, at version `flox`, instead of from
`$CODEX_HOME/plugins/cache/`, and never refreshes its cache copy.
Plugins are still turned on with `-c plugins.<id>.enabled=true`, where
`<id>` is `<plugin>@<marketplace>`. So `agent-stacks launch` can hand
codex plugins for one process without writing the cache.

`CODEX_FLOX_INSTRUCTIONS_FILE` is dropped: nothing set it.

Plugin data stays in `$CODEX_HOME/plugins/data`, and codex's own
install and uninstall still act only on the cache. A plugin folder may
be a link, but codex refuses hooks from a plugin that contains one. A
hook approval carries over between folders when the files are the
same. Executor capability discovery, off by default, reads only the
cache.

agent-stacks tells a patched codex by this variable's name in its
binary (agent-stacks ADR 0007).

The plugin root is also asked of codex upstream. If codex adds one,
the patch drops this part.

The codex build now runs a check that a plugin's MCP server and skill
load from the root and not without it, each codex run bounded to 60
seconds. A patch that compiles but stops loading plugins fails Hydra's
build instead of being caught by nothing. The build turns install
checks on itself, which also runs upstream's own install checks if
upstream turns them off. The other consequences above still hold.

## Amended 2026-11-30

The patch also adds a hidden `codex debug base-instructions` command,
which prints the instructions codex gives a model it does not know.
They are only in codex's binary (`models-manager/prompt.md`, included
at build), and codex refuses a model catalog entry without
instructions. `agent-stacks launch` hands codex a catalog of a local
model gateway's models, and fills each entry's instructions from this
command.

The codex build's check also runs the command, and fails when it
prints no instructions, so a codex bump that moves them is caught by
Hydra's build.

---

Extends [0008](0008-re-export-llm-agents-nix.md).
