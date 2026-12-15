# 0024. A re-exported package can carry a patch

Date: 2026-10-22

Status: Proposed

## Context

ADR 0008 publishes the `llm-agents.nix` packages as upstream builds
them. agent-stacks passes skills to codex in `CODEX_FLOX_SKILL_ROOTS`,
which upstream codex doesn't read. agent-stacks ADR 0007 adds it with
`flox-fragments.patch`, and without the patch `agent-stacks doctor`
reports codex as degraded. floxenvs builds its own patched codex and
can't drop it until this set publishes one.

The options:

- **Package codex under `pkgs/`.** It would clash with the re-export,
  `nix flake check` would build it on GitHub runners, and we would own
  upstream's whole recipe.
- **Upstream.** The env vars serve agent-stacks, not codex users.
  codex 0.163 does have its own extra skill roots
  (`SkillsExtraRootsSet`), but only over the app-server protocol. If
  upstream exposed that on the command line, the patch could go.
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

- `+` The published codex passes `doctor`, so floxenvs can drop its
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

## Amended 2026-11-23

The patch now carries two env vars:

- `CODEX_FLOX_PLUGIN_ROOT` names a folder laid out as
  `<marketplace>/<plugin>/`. Codex loads a plugin with a folder there
  from that folder, at version `flox`, instead of from
  `$CODEX_HOME/plugins/cache/`, and never refreshes its cache copy.
  Plugins are still turned on with `-c plugins.<id>.enabled=true`,
  where `<id>` is `<plugin>@<marketplace>`. So `agent-stacks launch`
  can hand codex plugins for one process without writing the cache.
- `CODEX_FLOX_SKILL_ROOTS` stays until agent-stacks stops setting it.

`CODEX_FLOX_INSTRUCTIONS_FILE` is dropped: nothing set it.

Plugin data stays in `$CODEX_HOME/plugins/data`, and codex's own
install and uninstall still act only on the cache. A plugin folder may
be a link, but codex refuses hooks from a plugin that contains one. A
hook approval carries over between folders when the files are the
same. Executor capability discovery, off by default, reads only the
cache.

agent-stacks will tell a patched codex by this variable's name once
its launch uses it; today it still looks for `CODEX_FLOX_SKILL_ROOTS`.

The plugin root is also asked of codex upstream. If codex adds one,
the patch drops this part.

The codex build now runs a check that a plugin loads from the root and
not without it. A patch that compiles but stops loading plugins fails
Hydra's build instead of being caught by nothing. The other
consequences above still hold.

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

## Amended 2026-12-15

agent-deck gets a patch too, `agent-deck-home.patch`, applied the
same way. `agent-stacks launch agent-deck` seeds a config in a
private folder and starts agent-deck with `AGENT_DECK_HOME` naming
it, but upstream agent-deck resolves every path from the XDG dirs
only, so the seeded config was ignored.

With the patch, an absolute `AGENT_DECK_HOME` holds agent-deck's
config, data and cache side by side, in the flat layout of
`~/.agent-deck`, and neither the XDG dirs nor `~/.agent-deck` are
read. An empty or relative value is ignored. agent-deck refuses a
home that someone else could write to: one not owned by the user,
or writable by its group or by others.

Unlike codex's, this change serves every agent-deck user who runs
two decks on one machine, and agent-deck's maintainer has opened it
upstream as
[agent-deck pull request #3616](https://github.com/asheshgoplani/agent-deck/pull/3616),
from
[discussion #2941](https://github.com/asheshgoplani/agent-deck/discussions/2941).
The patch is that pull request's diff, taken whole and unchanged,
and is dropped once a release carries it.

The agent-deck build runs a check that `agent-deck --help` reports
its config file in `AGENT_DECK_HOME` when it is set, and in
`XDG_CONFIG_HOME` when it is not, so a bump that breaks the patch
fails Hydra's build. agent-deck no longer comes from
`cache.numtide.com` either, and Hydra runs its test suite on every
bump.

The overlay also patches terminal-browser, until a release carries
the fix proposed upstream as
[zenbu-labs/terminal-browser#493](https://github.com/zenbu-labs/terminal-browser/pull/493).
Through tmux, its engine re-sends each whole frame under the same
image id, so the terminal drops the shown image before the new one is
in, and a tmux split blinks while scrolling. agent-stacks sessions run
in tmux under agent-deck, so every user of the package there sees it.

terminal-browser is packaged from the prebuilt release, so the
overlay rebuilds only its `pixel.node` engine from the release's
source with the patch and swaps it in. Unlike codex, this patch is
temporary: the overlay pins the source to 0.19.0 and asserts that
version, so a bump fails to evaluate until someone checks for #493
and drops the patch or moves it.

- `-` The rebuilt engine has only an ad-hoc signature, so on darwin
  the overlay drops upstream's `codesignCheckHook`, which wants
  zenbu-labs' Developer ID on every Mach-O. Electron loads the
  engine. `versionCheckHook` isn't used there either: launching the
  app from `$out` left the bundle with flags the Nix daemon could not
  clear. An install check that the package ships the rebuilt engine
  runs on every system.
- `-` terminal-browser no longer comes from `cache.numtide.com`.

---

Extends [0008](0008-re-export-llm-agents-nix.md).
