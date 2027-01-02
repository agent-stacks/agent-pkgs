# The patched pi

The `pi` this set publishes is agent-stacks' build of pi: pi at a
release tag, built from its source with a few patches that let
`agent-stacks launch pi` hand it a stack for one process. Why it is
built this way is in
[ADR 0033](../decisions/0033-pi-is-built-from-its-git-tag-with-agent-stacks-patches.md).

## Where it is

| Path | What |
| ---- | ---- |
| `flake.nix`, input `pi-src` | pi's source at the pinned release tag |
| `overlays/pi/package.nix` | the build, the patch list and the patch level |
| `overlays/pi/*.patch` | one patch per change |
| `overlays/llm-agents.nix` | puts it in the llm-agents set as `pi` |

The output is laid out as llm-agents.nix's `pi` is: the Bun binary
and its assets under `libexec/pi/`, and `bin/pi`, a wrapper that sets
`PI_PACKAGE_DIR`, `PI_SKIP_VERSION_CHECK=1` and `PI_TELEMETRY=0` and
puts fd and ripgrep on `PATH`.

## Version

`pi --version` prints `<version>+agentstacks.<N>`, for example
`1.11.0+agentstacks.1`. `<version>` is the tag's. `<N>` is
`patchLevel` in `package.nix`: it starts at 1 for each tag and is
raised by one whenever the patches change and the tag does not.
agent-stacks reads the suffix to know this build's flags are there.
The derivation's `version` is the same string.

`pi --help` opens with a line saying it is agent-stacks' build.

## Patches

| File | What it changes |
| ---- | --------------- |
| `help-names-the-build.patch` | `pi --help` names this build |
| `mcp-config.patch` | adds `--mcp-config <file>` |
| `cli-resources-first.patch` | skills, prompts, themes from flags rank first |
| `collisions-printed.patch` | name clashes are reported at startup |
| `resources-command.patch` | adds `pi resources --json` |

The build's install check runs each patch's behaviour against the
built binary, with a throwaway `HOME`, so a patch that still applies
and compiles but no longer works fails the build.

## Flags

These are what `agent-stacks launch pi` relies on. Each one changes
nothing unless it is given, except the ranking of command-line
resources, which applies to every run.

### `--mcp-config <file>`

Repeatable. The file has the `mcpServers` shape of `mcp.json`.

- Its servers form the `cli` scope, which ranks above the user's
  `mcp.json` and the project's `.pi/mcp.json`. A server of the same
  name there is shadowed and recorded as a collision. Between two
  `--mcp-config` files, the first to name a server wins.
- It loads pi's built-in MCP extension even with `-ne` on the command
  line or `"-builtin:mcp"` in the settings. Only `--no-mcp` turns it
  off.
- It is read whether or not the project is trusted.
- A server in it cannot set `auth`. As for a project's `.pi/mcp.json`,
  only the user's own `mcp.json` may send a provider's credential, so
  a file the stack's author wrote cannot choose where it goes. Such a
  server is an error.
- A file that does not exist, or that pi cannot read as an
  `mcp.json`, is an error in every mode: pi prints it on stderr and
  exits 1, as it does when an extension fails to load. The run never
  goes on without the servers the stack names.
- `/mcp` changes to a `cli` server last for the session. pi never
  writes the file.
- `pi mcp list`, `login` and `logout` take it too, and label its
  servers `cli`. `pi mcp list` shows what each one shadows; `--json`
  adds `shadows`. `add` and `remove` refuse it.

### Command-line resources rank first

`--skill`, `--prompt-template` and `--theme` paths load before the
user's (`~/.pi/agent/`, settings) and the project's (`.pi/`)
resources, together with the resources of `-e` packages, which
upstream already ranks there. The first resource of a name wins, so a
stack's skill beats the user's skill of the same name, and the user's
is recorded as a `collision` diagnostic. Upstream loads these paths
last, so there the user's silently wins. `pi --help` says so under
each of the three flags.

### Clashes are reported

When two skills, prompt templates, themes or MCP servers share a name,
the one that loses is reported once at startup. That includes a
project server replacing the user's server of the same name, which
upstream pi does silently. A project entry that only overrides
`enabled`, `exposure` or `toolExposure` changes the user's server and
hides nothing, so it is not a clash.
What an extension adds once a session starts is not checked (see
`pi resources --json` below).

- In print, JSON and RPC mode, each clash is a `Warning:` line on
  stderr, also when the run then stops for want of a model:

  ```text
  Warning: skill "dupskill" from <loser> is skipped: <winner> has the same name
  Warning: MCP server "probe" from <file> (global) is skipped: <file> (cli) has the same name
  ```

- In the interactive startup, skill, prompt and theme clashes are in
  the header's warnings section, as upstream already shows them, and
  MCP server clashes are startup warnings.

MCP clashes are reported only when the built-in MCP extension loads,
since otherwise no server connects. The lines are for people;
`agent-stacks` reads clashes from `pi resources --json`.

### `pi resources --json`

`pi resources --json [options]` takes the options of a normal run
(`--skill`, `--prompt-template`, `--theme`, `-e`, `--mcp-config`,
`-ne`, `--no-mcp`, `--approve` and the rest), loads what that run
would load, prints it as JSON on stdout and exits 0. It starts no
session, connects no MCP server and calls no model, so it needs no
login. Extensions do load, so their factories run, as with
`pi --help -e <path>`. Warnings go to stderr. `--json` must come
right after `resources`. Otherwise, `pi resources` alone included,
the words are a prompt, as upstream reads them.

The report holds what comes from flags, settings and files. It does
not hold what an extension adds once a session starts: skills, prompt
templates and themes it returns from `resources_discover`, and MCP
servers it adds with `pi.registerMcpServer()`. The clash warnings
below have the same limit.

```json
{
  "version": "1.11.0+agentstacks.1",
  "cwd": "/path/to/project",
  "projectTrusted": true,
  "skills": [
    {
      "name": "dupskill",
      "path": "/stack/skills/dupskill/SKILL.md",
      "source": "local",
      "scope": "temporary",
      "origin": "top-level",
      "shadows": [{ "path": "/home/u/.pi/agent/skills/dupskill/SKILL.md" }]
    }
  ],
  "prompts": [],
  "themes": [],
  "extensions": [
    {
      "path": "/stack/dev.pi/extensions/x.js",
      "source": "cli",
      "scope": "temporary",
      "origin": "top-level",
      "builtin": false,
      "commands": ["x"],
      "tools": [],
      "flags": []
    }
  ],
  "mcp": {
    "loaded": true,
    "configs": ["/launch/pi/mcp.json"],
    "servers": [
      {
        "name": "probe",
        "source": "/launch/pi/mcp.json",
        "scope": "cli",
        "enabled": true,
        "exposure": "codemode",
        "transport": "node",
        "shadows": [{ "source": "/home/u/.pi/agent/mcp.json", "scope": "global" }]
      }
    ]
  },
  "errors": []
}
```

- `skills`, `prompts` and `themes` hold what loads, each with pi's
  source info (`source`, `scope`, `origin`) and the files of the same
  name it shadows.
- `extensions` holds every extension that loads, the built-in ones
  (`builtin: true`, path `builtin:<name>`) among them, and packages the
  user installed through pi's settings.
- `mcp.loaded` says whether the built-in MCP extension loads; when it
  does not, `servers` is empty, since none would connect. `servers`
  are those of the `mcp.json` files and `--mcp-config`, not those an
  extension registers at run time. `transport` is the command or URL,
  without arguments, headers or environment.
- `errors` holds problems found while loading: missing paths, invalid
  files, extensions that failed to load, MCP config errors.

## The pin, and how it moves

pi is pinned to one release tag, the `pi-src` input in `flake.nix`.
Evaluation fails for a tag below 0.99.0, the first with the built-in
MCP extension and `pi.registerMcpServer`.

The tag follows the version llm-agents.nix packages
([ADR 0034](../decisions/0034-pi-follows-the-version-llm-agents-nix-packages.md)).
The hourly `update-flake-lock.yml` run reads `version` from
llm-agents.nix's `packages/pi/hashes.json` after updating the inputs.
When it differs from the tag, the run rewrites the tag to
`v<version>`, sets `patchLevel` back to 1 and locks `pi-src` again,
in the same commit as the rest of the lock update.

Nothing builds pi before that lands. When a patch no longer applies
or builds, Hydra fails `pi` and every plugin whose pi package is
checked against it, and the patches have to be rebased by hand, as
below, keeping the tag the lock update chose.

To change the patches without changing the tag, edit them as in steps
2 and 3 below and raise `patchLevel` in `package.nix` by one.

To rebase the patches onto a new tag:

1. Read pi's `CHANGELOG.md` between the last tag that built and the
   new one for changes where the patches sit: `src/cli/args.ts`,
   `src/main.ts`, `src/core/resource-loader.ts` and
   `src/extensions/mcp/` in `packages/coding-agent`.
2. Apply the patches to a clone of the new tag, in the order
   `package.nix` lists them, committing each, then write each back as
   the diff of its own commit:

   ```sh
   git clone --branch v<new> https://github.com/earendil-works/pi
   cd pi
   # the order package.nix lists them in
   patches="help-names-the-build mcp-config cli-resources-first
            collisions-printed resources-command"
   for p in $patches; do
     git apply --3way ../agent-pkgs/overlays/pi/$p.patch || break
     git add -A && git commit -qm $p
   done
   # after fixing any that failed, committed with the same message:
   for p in $patches; do
     c=$(git log -1 --format=%H --grep="^$p\$")
     git diff $c~1 $c > ../agent-pkgs/overlays/pi/$p.patch
   done
   ```

   A patch that no longer applies names the change to redo. Keep each
   change in its own patch.
3. Build and test the clone as pi's maintainers do. With Node 22,
   fd, ripgrep and git on `PATH`, and a throwaway `HOME`:

   ```sh
   npm ci --ignore-scripts
   curl -fsSo /tmp/catalog.json \
     "https://pi.dev/api/models/revisions/$(jq -r .revision nix/model-catalog.json)?types=chat,image,classifier"
   node packages/ai/scripts/hydrate-model-catalog.ts /tmp/catalog.json
   npm run build:offline
   npx tsc --noEmit
   (cd packages/coding-agent && npx vitest --run)
   ```

   The patches bring their own tests, `test/agentstacks-*.test.ts`.
   A failure in pi's other tests that the unpatched tag shares is
   upstream's; one that it doesn't is the patches'.
4. In this repository, check that the tag of `pi-src` in `flake.nix`
   is the new one and `patchLevel` is 1. The lock update has set both;
   set them by hand only to rebase ahead of it.
5. `nix build .#pi`. The install check runs each patch's behaviour
   against the built binary and fails the build when one is lost.
6. Run agent-stacks' conformance suite for pi against the result,
   once agent-stacks has one: it checks each flag the way
   `agent-stacks launch pi` uses it.
7. Open the pull request with the new version in its title, and update
   the version in the example output above if it changed.
