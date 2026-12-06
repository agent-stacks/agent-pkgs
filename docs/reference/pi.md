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
`1.7.0+agentstacks.1`. `<version>` is the tag's. `<N>` is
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
| `cli-resources-first.patch` | `--skill`, `--prompt-template` and `--theme` rank first |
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
- A file that does not exist is a config error, reported as other
  `mcp.json` errors are.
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
last, so there the user's silently wins.

### Clashes are reported

When two skills, prompt templates, themes or MCP servers share a name,
the one that loses is reported once at startup:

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
`pi --help -e <path>`. Warnings go to stderr. Without `--json`,
`pi resources` is a prompt, as upstream reads it.

```json
{
  "version": "1.7.0+agentstacks.1",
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
