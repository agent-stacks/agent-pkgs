# Overview

## The pipeline

```text
upstream repo ──(agent-stacks import, impure)──▶ pkgs/<name>/default.nix
                                                     │  committed, pinned
                                                     ▼
                                    buildAgentPlugin (pure Nix)
                                                     │
                                                     ▼
                            $out/share/agent-plugins/<name>/
                                                     │
                                    mkAgentStack (composition)
                                                     ▼
                                              an Agent Stack
```

`agent-stacks import` is the impure generator (nvfetcher model): it
discovers skills in a source repo, pins everything (commit +
hashes), and writes one generated `default.nix` per plugin into
`pkgs/`. The generated file's shape is the
[import→builder contract](../reference/import-contract.md); how the
generator reaches it is documented where the generator lives, in the
agent-stacks repo (`docs/reference/import-command.md` and the decision
records beside it).

`buildAgentPlugin` is pure: no network at build time. It assembles
the canonical Agent Plugins layout from the pinned src, rewrites
shebangs and `mcp.json` commands to plugin-local store-path symlinks
so the interpreters land in the closure
([ADR 0006](../decisions/0006-runtime-substitution.md)), and
validates the result with `agent-stacks check-plugin` when the binary
is available ([ADR 0002](../decisions/0002-optional-check-phase.md)).

## Composition

`mkAgentStack` composes plugins and one harness into a stack: the
neutral plugin layout and a launcher named after the stack. It bakes
no per-harness trees, because `agent-stacks launch` adapts plugins to
the agent just in time; how that staging works is described in the
agent-stacks repo, `docs/architecture/launch.md`.

A built stack already says what it runs, so its launcher sets
`AGENT_STACKS_STACK_FILE=none` unless the caller named a file. An
agent-stacks that reads a project's `stack.json` then skips it, and one
that does not ignores the variable. The variable reaches what the
launcher starts, not a server that was already running.

A stack can also carry models and name a model gateway
([ADR 0031][adr-0031]).
Each model, a `buildAgentModel` package, is linked into
`share/agent-models/<name>`, and a `gateway`, an `agent-gateway-*`
package, gives the stack `bin/<name>-gateway`, its `serve` over those
models. The launcher exports the gateway's binary as
`AGENT_STACKS_GATEWAY` and never starts it. Evaluation refuses a model
the gateway cannot load.

[adr-0031]: ../decisions/0031-a-stack-links-its-models-and-wraps-its-gateway.md

Auditing is not part of a stack
([ADR 0021](../decisions/0021-a-stack-has-no-audit-output.md)). A
built stack is audited with the CLI, `agent-stacks audit ./result`,
or one plugin at a time,
`agent-stacks audit ./result/share/agent-plugins/<name>`, both with
agent-stacks 0.10.0 or later.

## Package discovery

Every subdirectory of `pkgs/` with a `default.nix` becomes a flake
package. `mkPackages` builds them with `pkgs.newScope` over a
self-referential scope, not plain `callPackage` — no central list,
and a package in `pkgs/` may take another package in `pkgs/` as an
argument, which is how a stack names its plugins. `flake.nix` also
exposes `lib.buildAgentPlugin`, `lib.buildAgentModel` and
`lib.mkAgentStack` per system, and `checks` covering every package in
`pkgs/` plus assertions on the builder itself, such as
`runtime-candidates`.

Not everything in `pkgs/` is a plugin. `agent-stacks`, the
`agent-sandbox-*` launchers, the `agent-gateway-*` model gateways
and `skillspector`, the scanner `agent-stacks audit` runs, are
discovered the same way. `skillspector`
is built with uv2nix from the `uv.lock` upstream ships at the release
tag its `source.json` pins, fetched at evaluation. The uv2nix
libraries are flake inputs (`pyproject-nix`, `uv2nix`,
`pyproject-build-systems`) that follow this flake's nixpkgs, and they
reach the package through the same scope
([ADR 0020](../decisions/0020-skillspector-is-packaged-for-the-plugin-audit.md)).
`agent-stacks` is the published binary wrapped with `skillspector` on
its PATH, so it audits with nothing else installed; plugin builds and
stacks run the bare binary, its `passthru.unwrapped`.
`impeccable-engine` is the Rust binary impeccable's skill runs, built
from the commit `agent-plugin-impeccable` pins, which ships it so the
skill never downloads one
([ADR 0025](../decisions/0025-a-skills-own-engine-is-built-from-the-skills-source.md)).
`omlx` is the oMLX inference server, headless, which serves a local
MLX model to an agent over the OpenAI and Anthropic APIs. MLX runs
on Metal, so it is built for aarch64-darwin only. It is built with
the same uv2nix inputs as `skillspector`, from a `uv.lock` kept next
to it that locks oMLX at a release tag with its `mcp`, `grammar` and
`audio` extras, on the prebuilt mlx wheels from PyPI. Its
`update.sh` moves the tag and regenerates the lock
([Package updates](#package-updates)).

`agent-model-*` packages are models, written by
`agent-stacks import hf:<org>/<repo>` like a plugin is, as a
`default.json` call to `buildAgentModel` with the same custom markers
([import contract](../reference/import-contract.md), "Model
packages"). The hourly replay re-imports them with the plugins, to
the repository's newer commit, once the pinned `agent-stacks` can
import `hf:`; until then it skips them and says so.
`agent-gateway-llama-cpp-cuda` is `agent-gateway-llama-cpp` over
nixpkgs' CUDA build of llama.cpp, for Linux; the package set allows
the CUDA EULA its CUDA libraries are under
([ADR 0032](../decisions/0032-the-cuda-gateway-is-a-package-of-its-own.md)).
`agent-stack-claude-qwen3-8b` is a stack written by hand: Claude Code
on Qwen3 8B, the MLX model and `agent-gateway-omlx` on aarch64-darwin
and the GGUF one and `agent-gateway-llama-cpp` elsewhere.

A package in `pkgs/` whose `meta.platforms` excludes a system is left
out of that system's `packages` and `hydraJobs.packages`, as the
re-export below is filtered.

`packages` is wider than `pkgs/`. Every agent CLI packaged by
`numtide/llm-agents.nix` is re-exported into it, rebuilt against the
nixpkgs this set pins via that flake's `overlays.shared-nixpkgs`, and
filtered to derivations that are available on the platform and not
broken. A name defined in both places resolves to the one in `pkgs/`
and warns. The re-exported packages are not in `checks`, only in
`packages` and `hydraJobs.packages`; the reasoning is in
[decisions/0008](../decisions/0008-re-export-llm-agents-nix.md).

An overlay, `overlays/llm-agents.nix`, patches the llm-agents set
before it is re-exported. It patches codex and agent-deck. codex is
patched so `agent-stacks launch` can pass it skills, and plugins
once launch uses `CODEX_FLOX_PLUGIN_ROOT`, and read the instructions
codex gives a model it does not know with
`codex debug base-instructions`, for the model catalog it hands codex
for a local model gateway. agent-deck is patched so it keeps all its
config, data and cache in `AGENT_DECK_HOME`, where launch seeds its
config
([decisions/0024](../decisions/0024-a-re-exported-package-can-carry-a-patch.md)).
It replaces pi with a build from pi's git tag, pinned by the
`pi-src` input, with the patches `agent-stacks launch pi` needs
([decisions/0033](../decisions/0033-pi-is-built-from-its-git-tag-with-agent-stacks-patches.md),
[reference/pi.md](../reference/pi.md)).
Until a release carries the fix, it also rebuilds terminal-browser's
engine so a tmux split stops blinking while scrolling.

Spec conformance is not a separate check. `buildAgentPlugin` runs
`agent-stacks check-plugin` on every plugin it builds, so a tree that
violates the Agent Plugins or Agent Skills spec fails its own build.

## CI

GitHub Actions (ubuntu, ubuntu arm and macos) with
`flox/install-flox-action` and `flox/configure-nix-action`, bundled
into the `nix-setup` composite action. CI runs `nix flake check -L` on
every runner, and `--all-systems` once on one of them, for any
declared system no runner covers. `systems` is the three the runners
cover, so that step finds nothing today; it is there so that declaring
a fourth does not go unevaluated until Hydra.

`checks` is the gates — the non-package checks — so that builds the
gates and evaluates every output, and builds no package. A package is
Hydra's, from `packages.*` across every system. It was `checks =
mkChecks` until 2026-10-13, which meant every push built all 315
packages twice; AI-915 records the reasoning.

So a pull request proves that everything evaluates and that the gates
pass, and not that a package builds. Hydra proves that, continuously.
`summary` is the one check branch protection requires.

The replay and lock workflows verify a staged commit by calling
`ci.yml` on that commit, so what a check means is decided in one place
and a staged commit gets exactly what a pull request gets. They built
every plugin package for three systems until 2026-10-13, which spent
about an hour of runner time a cycle to reach Hydra's conclusion later
than Hydra does.

`update-agent-stacks` keeps a matrix of its own instead. It builds one
package and runs the binary in an installCheck, which is the thing
`ci.yml` no longer does for any package.

`update-pkgs` keeps a matrix of its own too, one entry per package
with an `update.sh`; see [Package updates](#package-updates).

The binary cache is populated separately by Hydra (Distribution
project); CI stays plain and forkable.

The update workflows report to Sentry through the
`sentry-checkin` action. The scheduled ones (the two hourly ones and
`update-pkgs`, with one monitor per schedule) send a cron check-in when
they start and another when a closing `monitor` job sees how the run
ended; `update-agent-stacks`, which is dispatched, sends a failure
event only. The monitor configuration (schedule, margins, thresholds)
lives in `.github/actions/sentry-checkin/checkin.sh` and is upserted on
every check-in. The DSN arrives as the organization secret
`MANAGED_PIPELINE_SENTRY_DSN`, which deltaops syncs from 1Password;
without it the action sends nothing, so a fork runs the same
workflows unchanged. `workflows-lint`
in `ci.yml` checks that each `monitor` job waits for every other job.

## Package updates

Plugins and models move with the hourly replay, and agent CLIs,
nixpkgs and the uv2nix libraries with the hourly flake.lock update,
which moves every flake input. A package that tracks an upstream release
outside both, such as `omlx` and `skillspector`, has an `update.sh`
in its directory, and `update-pkgs.yml` runs every one. The contract
each script keeps:

- `update.sh` with no arguments moves the package to upstream's newest
  stable release, or exits 0 having changed nothing when it is already
  there. "Stable" is the highest plain `vX.Y.Z` that is neither a
  draft nor a pre-release; the tag is read as well as the flag, because
  oMLX publishes release candidates without flagging them.
- `update.sh --relock` refreshes the dependencies at the current
  version, or exits 0 having changed nothing. A package with no lock
  of its own, such as `skillspector`, which builds from the `uv.lock`
  upstream ships, says so and exits 0.
- It changes only its own directory, and `flake.nix` or `flake.lock`
  if it moves an input. It may use `uv`, `python3`, `curl`, `git` and
  `nix`, and reads `GITHUB_TOKEN` when set. No hash is kept by hand:
  each script writes whatever the build needs.
- A stub-based test beside it, `update.test.sh`, is a flake check.

`update-pkgs.yml` runs the release kind daily and the relock kind on
Mondays; a dispatch chooses the kind and, optionally, one package.
For each package, through `update-pkg.yml`, it runs the script in a
job that holds no secret and only a read-only `GITHUB_TOKEN`, since
`uv lock` can run upstream build code and the updater app can push
past main's pull request rule. That job hands the change on as a patch.
The package is built on a runner for each system it is built for
(`ubuntu-24.04`, `ubuntu-24.04-arm`, `macos-26`), which runs its
install check. Only once every build passes does a last job mint the
app token, scoped to contents and pull requests, check that the patch
touches only the package's directory, `flake.nix` and `flake.lock`
and gives the tree that was built, commit it as agent-stacks-updater
as `chore(<package>): <version>`, or `chore(<package>): re-lock the
dependencies of <version>`, push `update/<package>` and open or
update the pull request, with the script's output in it. That last
job runs only from main; a dispatch from another branch runs the
script and the builds and stops there.

One branch and one pull request serve both kinds. A release bump
re-locks as well, so it replaces a pending re-lock; a re-lock leaves a
pending release bump alone. A run whose change the open pull request
already carries pushes nothing, even when main has moved since. A
failed build pushes nothing either, so the next run tries again. A
release bump closed without merging rejects its version: no later run
opens it again, and the next release opens a new one. Unlike the
other update workflows it never lands on main: a release, or a
re-resolved lock, is worth a reviewer's look first.
