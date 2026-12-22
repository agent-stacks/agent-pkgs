# Decision records

Significant, hard-to-reverse choices for `agent-pkgs`, recorded so
the reasoning survives the people who made it. One decision per file,
numbered in order. A record is immutable once accepted: to change a
decision, add a new record that supersedes the old one.

Format and process live in [template.md](template.md).

## Decisions that live in agent-stacks

The tool owns what a plugin is called and what a valid one looks like,
so those records are in that repository rather than restated here. The
ones this package set is built on:

| # | Decision |
| ---- | -------- |
| agent-stacks 0021 | How import finds plugins and their skills; a root `SKILL.md` is one skill among those below it, and the builder copies it without them |
| agent-stacks 0019 | A plugin's directory must be named after its manifest, and nothing renames it |
| agent-stacks 0017 | A package directory belongs to one upstream, and `--name` is the way out |
| agent-stacks 0018 | Import hands the builder the manifest and servers it checked |
| agent-stacks 0020 | The CLI is the commercial surface; the ecosystem stays open — why the tool is unfree while this set is not |

These records cover the Nix side only: the builders, the package set,
and the contract this repo meets agent-stacks at. Decisions about
`agent-stacks import`, `check-plugin` or `launch` are recorded in the
agent-stacks repo, under `docs/decisions/`. A record here that depends
on one of those links to it rather than restating it.

| # | Decision |
| ---- | -------- |
| [0001](0001-flake-only-entry-point.md) | Flake-only entry point |
| [0002](0002-optional-check-phase.md) | Optional check phase until the -bin package exists (its `floxAgent ? null` default overturned by 0013) |
| [0003](0003-upstream-manifest-wins.md) | Upstream plugin.json wins; manifest argument fills the gap (superseded by 0009) |
| [0004](0004-skill-selection-precedence.md) | Skill selection: explicit args, then lock file, then passthrough |
| [0005](0005-canonical-output-layout.md) | Canonical output under share/agent-plugins/ |
| [0006](0006-runtime-substitution.md) | Runtime substitution: plugin-local bin/, deterministic scope |
| [0007](0007-one-harness-per-stack.md) | One harness per stack, detected from the binary |
| [0008](0008-re-export-llm-agents-nix.md) | Re-export llm-agents.nix into the package set |
| [0009](0009-assembled-package-from-arguments.md) | An assembled package is built from its arguments |
| [0010](0010-stack-launcher-reuses-flox-agent-launch.md) | A stack's launcher execs `agent-stacks launch` |
| [0011](0011-skill-and-tool-are-separate-packages.md) | A skill and the tool it drives are separate packages |
| [0012](0012-skill-content-is-pruned.md) | Skill content is pruned by a fixed list |
| [0013](0013-assembly-lives-in-flox-agent.md) | Assembly lives in agent-stacks |
| [0014](0014-generated-package-meta.md) | A generated package's meta asserts only what is known (a licence may also be named in `meta`, 0018) |
| [0015](0015-the-re-export-is-a-named-list.md) | What the re-export publishes is a named list, not a rule |
| [0016](0016-plugin-root-code-ships-when-skills-reference-it.md) | Plugin-root code ships when a plugin's skills reference it |
| [0017](0017-checks-live-where-the-behaviour-lives.md) | Checks live where the behaviour lives; this flake does not assert what the binary writes |
| [0018](0018-a-licence-named-in-meta.md) | A `meta.license` given as a string names a licence |
| [0019](0019-an-upstream-bin-ships-beside-the-interpreter-links.md) | An upstream `bin/` ships beside the interpreter links |
| [0020](0020-skillspector-is-packaged-for-the-plugin-audit.md) | SkillSpector is packaged here for the plugin audit |
| [0021](0021-a-stack-has-no-audit-output.md) | A stack has no audit output |
| [0022](0022-plugins-are-audited-in-ci-and-the-result-is-kept-beside-the-package.md) | Plugins are audited in CI and the result is kept beside the package |
| [0023](0023-the-plugin-declares-packages-and-the-build-finds-binaries-in-them.md) | The plugin declares packages, and the build finds binaries in them |
| [0024](0024-a-re-exported-package-can-carry-a-patch.md) | A re-exported package can carry a patch |
| [0025](0025-a-skills-own-engine-is-built-from-the-skills-source.md) | A skill's own engine is built from the skill's source |
| [0026](0026-the-builder-and-the-binary-come-from-import.md) | The builder and the binary come from import |
| [0027](0027-a-plugin-import-cannot-read-is-written-by-hand.md) | A plugin import cannot read is written by hand |
| [0028](0028-the-call-file-is-default-json.md) | The call file is default.json, and imports pass --pkgs-dir |
| [0029](0029-the-audit-leaves-out-what-a-reviewed-baseline-lists.md) | The audit leaves out what a reviewed baseline lists |
| [0030](0030-a-servers-dependencies-are-their-own-package.md) | A server's dependencies are their own package |
| [0031](0031-a-stack-links-its-models-and-wraps-its-gateway.md) | A stack links its models and wraps its gateway |
| [0032](0032-the-cuda-gateway-is-a-package-of-its-own.md) | The CUDA gateway is a package of its own |
| [0033](0033-pi-is-built-from-its-git-tag-with-agent-stacks-patches.md) | pi is built from its git tag with agent-stacks' patches |
| [0034](0034-pi-follows-the-version-llm-agents-nix-packages.md) | pi follows the version llm-agents.nix packages |
