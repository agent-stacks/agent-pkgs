# 0033. pi is built from its git tag with agent-stacks' patches

Date: 2026-12-06

Status: Proposed

Note: how the tag moves is superseded by
[0034](0034-pi-follows-the-version-llm-agents-nix-packages.md): the
hourly lock update moves it to llm-agents.nix's version, not a
reviewed pull request. The rest of this decision stands.

## Context

`agent-stacks launch pi` hands pi a stack's skills, MCP servers and pi
packages for one process. pi as released can't take all of that:

- MCP servers come only from the user's and the project's `mcp.json`.
  A process can add one only through an extension, and a same-named
  server in either file then wins without a word.
- `--skill`, `--prompt-template` and `--theme` paths load after the
  user's and the project's resources, so a user's skill of the same
  name silently replaces the stack's.
- pi computes a diagnostic for each such clash, but prints none in
  print or RPC mode.
- Nothing prints what a run would load without starting a session.

agent-stacks decided to carry a patch to pi that adds what it needs as
command-line flags, as an agent-pkgs overlay, not proposed upstream.
The flags serve agent stacks, not pi's users at large.

llm-agents.nix, which ADR 0008 re-exports, builds pi from the npm
tarball. The tarball's code is a minified esbuild bundle (one chunk is
2.6 MB), so a patch has nothing to hold on to. ADR 0024's way of
patching, `overrideAttrs` adding `patches` to upstream's recipe, does
not apply.

pi is a monorepo of TypeScript packages with an npm lockfile at its
root, and its own `nix/package.nix` builds every package from the
source with `importNpmLock`. Its release binary is a Bun binary
compiled from the built `packages/coding-agent`, which is what
llm-agents.nix also compiles from the tarball.

The options:

- **Patch the tarball's unbundled `dist/` JavaScript**, which it also
  ships, and bundle again. Patches against compiled output break on
  every release and are unreadable in review.
- **Build from the git tag.** The patches are against the TypeScript
  pi's own contributors write, and the build is upstream's own.
- **A fork of pi** with the patches committed. One more repository to
  keep, and the patches stop being visible as a short list.

## Decision

We will build pi from its git tag with the patches applied, in
`overlays/pi/`, and put it in the llm-agents set in place of upstream's
`pi`, through `overlays/llm-agents.nix`.

- The source is the flake input `pi-src`, at a release tag named in
  its URL. It moves only by editing the tag in a reviewed pull
  request. The hourly lock update runs `nix flake update` on every
  input, but the tag still names the same commit, so pi stays put.
  Only a tag upstream moved after the release would change it.
- The workspace is installed from the tag's lockfile with
  `importNpmLock` and built with upstream's `npm run build:offline`,
  after the model catalog the tag pins is fetched and hydrated, as
  upstream's `nix/package.nix` does. The binary is compiled with the
  arguments of upstream's `build:binary`, plus
  `--compile-autoload-package-json`, as llm-agents.nix compiles it.
- bun is the one llm-agents.nix pins for its bun-compiled packages,
  since `bun build --compile` copies it into the binary.
- The output has llm-agents.nix's layout: the binary and its assets
  under `libexec/pi/`, and a wrapper that sets `PI_PACKAGE_DIR`,
  `PI_SKIP_VERSION_CHECK=1` and `PI_TELEMETRY=0` and puts fd and
  ripgrep on `PATH`.
- Each change is one patch file in `overlays/pi/`, applied in the order
  `package.nix` lists them, so a rebase that fails names the change.
- `pi --version` prints `<tag version>+agentstacks.<N>`. The suffix is
  written into the `package.json` beside the binary, where pi reads
  its version. `N` is raised when the patches change and the tag does
  not, and starts at 1 for each tag. agent-stacks reads the suffix to
  know the flags are there. `pi --help` says it is agent-stacks'
  build.
- The build's install check runs each patch's behaviour, so a patch
  that applies and compiles but stops working fails the build.

pi is pinned to one release tag, 0.99.0 or later, the first with the
built-in MCP extension. A bump rebases the patches, runs pi's own
tests with them, and passes agent-stacks' conformance suite for pi.

What may go in the patch:

- a command-line flag or subcommand that lets `agent-stacks launch pi`
  hand pi a stack for one process, or report what pi loads;
- the ranking of command-line resources above the user's, so the
  stack wins a clash, and the report of every clash;
- a line at the top of `pi --help` saying this is agent-stacks' build,
  so a user can tell it from upstream's.

What may not:

- a change to what pi writes under the user's `~/.pi`, or to the
  user's settings;
- a change that acts without its flag being given, other than the
  last two above;
- anything every pi user would want: that is proposed upstream
  instead, and the patch drops it once a release has it.

Each patch adds its own case to the install check, and its own tests
to pi's suite where its code can be tested there. The full list of
flags and the bump procedure are in
[reference/pi.md](../reference/pi.md).

## Consequences

- `+` The patches are against readable TypeScript, at stable seams,
  and the build is the one pi's maintainers keep working.
- `+` The published `pi` is the one `agent-stacks launch` needs, so a
  user of a stack gets the flags without doing anything.
- `-` We own a fork in all but name. pi ships about two releases a
  week; each bump is deliberate and needs the patches rebased.
- `-` pi no longer follows llm-agents.nix's daily updates and is not
  substituted from `cache.numtide.com`. Hydra builds it on every
  change to its inputs.
- `-` A user running pi outside a stack, from this set, gets the
  patched build. The flags change nothing unless given, except the
  ranking of `--skill`, `--prompt-template` and `--theme`, which the
  help and the reference describe.
- `-` The clash report and `pi resources --json` see what pi reads
  from flags, settings and files. A skill, prompt, theme or MCP server
  an extension adds once a session starts (`resources_discover`,
  `pi.registerMcpServer()`) is in neither.
- `-` The build fetches the model catalog from pi.dev by its pinned
  hash, as upstream's does.
- `-` `pi-acp`, `kandev` and `orbi-cli` keep upstream's unpatched pi.
  llm-agents.nix builds them against pi from its own internal scope,
  which the overlay can't reach, as with codex (ADR 0024).

---

Extends [0008](0008-re-export-llm-agents-nix.md) and
[0024](0024-a-re-exported-package-can-carry-a-patch.md).
