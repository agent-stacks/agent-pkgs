# `mkAgentStack`

Composes agent plugins and one harness into a runnable stack.

```nix
mkAgentStack {
  name = "my-stack";
  harness = "claude";
  plugins = [ agent-plugin-foo agent-plugin-bar ];
}
```

Building that produces `bin/my-stack`. Running it starts the agent
through `agent-stacks launch`, which reads the stack's
`share/agent-plugins` layout and stages the plugins in whatever shape
the agent expects. That staging is documented in the agent-stacks
repo, `docs/architecture/launch.md`.

## Arguments

| Argument | Default | Meaning |
| ----------------- | -------- | ------- |
| `name` | required | Stack name, and the launcher's name. |
| `harness` | required | The agent to run. See below. |
| `plugins` | `[ ]` | Packages built by `buildAgentPlugin`. |
| `agentStacks` | this set's | The agent-stacks package the launcher runs. |
| `modelRoles` | `{ }` | The model the agent uses for each of its roles. See below. |
| `modelSampling` | `{ }` | The sampling settings of each model. See [Sampling settings](#sampling-settings). |
| `models` | `[ ]` | Packages built by `buildAgentModel`. See [Models and the gateway](#models-and-the-gateway). |
| `gateway` | `null` | An `agent-gateway-*` package that serves them. |

`audit` is no longer an argument. Passing it fails evaluation with a
message saying it was removed; see [Auditing a
stack](#auditing-a-stack).

## agent-stacks

The launcher runs the `agent-stacks` package the
stack was built against, so a stack carries its own agent in its
closure instead of requiring one on the consumer's PATH. Stacks built
from this repo get `pkgs/agent-stacks`; pass `agentStacks` to bind a
different one.

At run time, `AGENT_STACKS_BIN` overrides it, for running a
stack against a local build. The deprecated `FLOX_AGENT_BIN` is still
read as a fallback when `AGENT_STACKS_BIN` is unset, so an existing
stack override does not break; `AGENT_STACKS_BIN` always wins when
both are set:

```sh
AGENT_STACKS_BIN=./agent-stacks ./result/bin/my-stack
```

## A project's stack.json

A project can keep default launch settings in a `stack.json` beside
its `.flox` folder, and `agent-stacks launch` reads it while the
project's environment is active (agent-stacks
`docs/reference/stack-json.md`). A built stack already says what it
runs, so its launcher exports `AGENT_STACKS_STACK_FILE=none`, which
tells launch to read no stack.json (Proposal 0007 of the agent-stacks
spec, rules 2.2 and 2.3, and agent-stacks ADR 0075, *A stack.json
holds a stack's launch defaults*). Neither is settled: the record is
Proposed, and the proposal's open question 6 asks whether a built
stack should apply the project's file instead. The same goes for a
home environment's `~/stack.json`, which launch reads in a shell that
activated it at startup: a built stack skips that file too. When launch
skips the active environment's file this way, it says so:

```text
note: /home/you/project/stack.json not read: AGENT_STACKS_STACK_FILE is none
```

Everything in the file is skipped, its sandbox included. A built stack
names no sandbox of its own, so when the project's stack.json names
one, the agent runs in no sandbox that launch starts, and that `note:`
is the only sign. (A stack whose harness is a desktop app runs under
the app's own sandbox, and launch sets a file's sandbox aside for it
either way.) The file's `model-url` and `default-model` no longer choose
the agent's model either. Only the file is skipped: variables the project's
environment sets still reach launch.

To get the project's sandbox back, name the file in
`AGENT_STACKS_STACK_FILE` by its absolute path. Launch then applies
the file's launch values by its usual rules: the stack's agent still
runs, so the file's `agent` is not used, and its `default-model` is set
aside when that `agent` is another one. The
launcher sets the variable only when it is unset or empty, so it keeps
yours. The file must be there, or launch stops. For any harness but a
desktop app, this is the only way to have launch start a built stack
in a sandbox, since the launcher hands every argument to the agent.
Inside the project's own activated environment (not under
`flox activate -r`, where `FLOX_ENV_PROJECT` is only the folder you
started in), this names its file:

```sh
AGENT_STACKS_STACK_FILE="$FLOX_ENV_PROJECT/stack.json" ./result/bin/my-stack
```

A named file's `model-url` ranks above the stack's own gateway and any
remote model it declares (agent-stacks `docs/reference/model-gateway.md`,
"Where the gateway is"). So a file that names a sandbox and a
`model-url` sends the agent to that URL instead of the stack's model,
and a stack whose `modelRoles` name a model that URL does not serve
stops. To keep the stack's own model, name a file that sets only the
sandbox:

```json
{
  "$schema": "https://agent-stacks.org/schemas/stack-file/1.0.0/stack-file.schema.json",
  "launch": { "sandbox": "nono" }
}
```

The stack's agent still runs, whatever agent the file names. A value
set before the launcher runs, by an environment's `[vars]` or your
shell, is kept in the same way, and reaches every built stack you run
there.

Under `flox activate -r` started in a project folder, the active
environment is not that project's own, and launch reads no stack.json
anyway. There it warns that it does not read the project's file, but
not when the variable is `none` (rule 2.7 of the same proposal), so a
built stack says nothing.

Reading stack.json needs agent-stacks 0.10.0-654 or later.
`agent-stacks --version` prints only `0.10.0`; the build number is in
the package's name and store path, such as
`agent-stacks-bin-0.10.0-832-…`. The build this set pins as
`pkgs/agent-stacks` is one. An older one reads no stack.json and
ignores the variable, however the launcher reaches it: bound with
`agentStacks`, found on PATH when `agentStacks` is null, or named at
run time with `AGENT_STACKS_BIN` or `FLOX_AGENT_BIN`.

The variable stays set in the agent's environment. While it is `none`,
an `agent-stacks` command that inherits it (launch, list, doctor)
reads no stack.json either; only launch says which file it skipped. So
a launch you start inside the session, in any project, runs without the
sandbox that project's stack.json names, unless you name that file in
`AGENT_STACKS_STACK_FILE` for that launch. A server that a built stack
starts, such as tmux, passes the variable to later sessions until it
restarts, with the same effect in each of them.

A path you name stays set for the whole session in the same way. A
launch you start inside it, in any project, reads that named file and
not its own project's, and says nothing about the one it skips, so
another project's sandbox is lost without a word. For a launch in
another project, unset `AGENT_STACKS_STACK_FILE` so launch reads that
project's own file, or name it.

A desktop app does not read the launcher's environment, and neither
does a server that was already running. An `agent-stacks` command
started from either can read a stack.json.

## Model roles

Some agents use more than one model in a session. `modelRoles` says
which model the stack's agent uses for each of its roles, in the
agent's own words (Proposal 0002 of the agent-stacks spec, "Model
roles"):

```nix
mkAgentStack {
  name = "my-stack";
  harness = claude-code;
  modelRoles = {
    default = "qwen3-8b";
    haiku = "qwen3-0.6b";
  };
}
```

Every agent has `default`, the model it starts with. Claude Code
also has `fable`, `opus`, `sonnet`, `haiku` (which its background
tasks run on) and `subagent`; the other agents have only `default`.
A model is named by its directory under `share/agent-models/`, or,
for a model the stack does not carry, by the ID its gateway lists.

The launcher exports the roles as `AGENT_STACKS_MODEL_ROLES`,
`<role>=<model>` pairs separated by commas, and `agent-stacks launch`
does the rest when it finds a model gateway: it sets each role's
model in the agent's own settings, sets every role left out to the
default, warns about a role the agent does not have, and stops when a
role names a model the gateway does not serve (agent-stacks
`docs/reference/model-gateway.md`, and agent-stacks ADR 0054, *Launch
runs each model role on the model the stack declares*, in the series
agent-stacks restarted on 2026-11-17). With no gateway the roles are
not read. A stack without `modelRoles` does not export
`AGENT_STACKS_MODEL_ROLES`.

Reading the roles needs agent-stacks 0.10.0-331 or later. The build
this set pins as `pkgs/agent-stacks`, which a stack runs by default,
is one; an older one passed as `agentStacks` or with
`AGENT_STACKS_BIN` has no model gateway support and ignores
`AGENT_STACKS_MODEL_ROLES`.

Evaluation checks that each role and model is a string that can be
written into that value: no `,`, `=` or whitespace, and not empty.
When the stack carries `models`, each role must also name one of
them, by its name or its ID. A stack with no `models` can name any
model, since only launch sees what the gateway lists.

## Sampling settings

A model's `model.json` records the sampling settings its publisher
recommends, read from its `generation_config.json` when it is built.
`modelSampling` sets the stack's own over them, model by model:

```nix
mkAgentStack {
  name = "my-stack";
  harness = pi;
  models = [ inkling-2-mini ];
  modelSampling = {
    inkling-2-mini = { temperature = 0.6; topK = null; };
  };
}
```

The settings are `temperature`, `topP`, `topK` and `minP`. One the
stack gives replaces the model's; one it leaves out keeps it; `null`
removes it, so the server's own is used. A model is named as a role
names it: by its name, or for a model the stack does not carry, by
the ID its gateway lists.

The launcher exports the settings as `AGENT_STACKS_MODEL_SAMPLING`,
a JSON object, and `agent-stacks launch` hands each model's to the
agent where the agent has a setting for them, saying in one line
when it has none (agent-stacks `docs/reference/model-gateway.md`,
"Sampling settings", and agent-stacks ADR 0076, *Launch hands the
agent each model's sampling settings*). Today that is pi, over
`openai-chat-completions`. A stack without `modelSampling` does not
export `AGENT_STACKS_MODEL_SAMPLING`. An agent-stacks that predates
ADR 0076 ignores the variable.

Evaluation checks that each model's settings are an attribute set of
those four names, each `null` or in the range launch holds it to: a
`temperature` of 0 or more, a `topP` or `minP` from 0 to 1, and a
`topK` that is a whole number (an integer, not `20.0`) of 0 or more.
When the stack carries `models`, it also checks that each names one
of them.

## Models and the gateway

A stack can carry the models its agent runs on, and name the gateway
that serves them ([ADR 0031][adr-0031]):

[adr-0031]: ../decisions/0031-a-stack-links-its-models-and-wraps-its-gateway.md

```nix
mkAgentStack {
  name = "my-stack";
  harness = claude-code;
  models = [ qwen3-8b qwen3-0-6b ];
  gateway = agent-gateway-llama-cpp;
  modelRoles = {
    default = "qwen3-8b";
    haiku = "qwen3-0.6b";
  };
}
```

`models` are packages built by `buildAgentModel`. Each is linked,
not copied, as `share/agent-models/<name>`, pointing at the model
package's own directory, so a model is in the store once however many
stacks carry it.

`gateway` is an `agent-gateway-*` package: `agent-gateway-llama-cpp`
or `agent-gateway-ollama` for GGUF models,
`agent-gateway-llama-cpp-cuda` for them on Linux with an NVIDIA GPU,
`agent-gateway-omlx` for MLX ones on Apple silicon, or
`agent-gateway-litellm`, a router that loads no model and forwards
the aliases its config names to another gateway
([route-models-through-a-router.md](../guides/route-models-through-a-router.md)).
With one, the stack gains `bin/<name>-gateway`, which runs the
gateway's `serve` over the stack's `share/agent-models/`. Its
arguments pass through:

```sh
./result/bin/my-stack-gateway                       # 127.0.0.1:<default port>
./result/bin/my-stack-gateway --listen 127.0.0.1:9000
./result/bin/my-stack-gateway -- --ctx-size 16384   # to the server
```

`--listen` alone chooses the address: `serve` refuses a `--host` or
`--port` among the server's arguments, which would move the server
off the address it checked and decided its rules for.

The gateway still serves borrowed models from the Hugging Face cache
beside the stack's own, as its `serve` always does.

The launcher exports `AGENT_STACKS_GATEWAY`, the gateway package's
own binary, so `agent-stacks launch` and `agent-stacks doctor` can
run its `describe` and `status` (agent-stacks
`docs/reference/model-gateway.md`). The launcher never starts the
gateway: start `bin/<name>-gateway` first, in another terminal or as
a service. When nothing answers, launch stops and names it.
Launch looks for the gateway at the port its `describe` names, so a
gateway started with `--listen` at another address is found only
when `AGENT_STACKS_MODEL_URL` names that address too.

Either argument works alone. `models` with no `gateway` links the
models for a gateway the environment runs some other way, and a
`gateway` with no `models` serves borrowed models only. Launch
sends the agent to that gateway with no flag: `AGENT_STACKS_GATEWAY`
alone is a model source, and the gateway's `describe` gives its
port.

Evaluation checks each model against the gateway's
`passthru.agentGateway`, its `formats` and `platforms` (its
`acceleration`, the GPU backends its server is built with, is not
checked):

- the model's format must be one the gateway loads. The format is the
  model call's `format`, or `gguf` when one of its files is a `.gguf`.
  Safetensors weights are `mlx` or plain `safetensors` by their
  `config.json`, which evaluation does not read; for such a model the
  stack's build reads the format from `model.json` instead, and fails
  with the same message.
- the model's `meta.platforms` must include one of the gateway's.

A remote model, one with an `endpoint` and no files, is linked but
not checked: launch talks to its endpoint, and the gateway skips it.

The message names the stack, the model and the gateway:

```text
error: mkAgentStack: stack 'my-stack' carries models gateway
'agent-gateway-omlx' cannot serve:
  model 'qwen3-8b' is gguf, and gateway 'agent-gateway-omlx' loads mlx
```

With neither argument the stack has no `share/agent-models` and no
`bin/<name>-gateway`, and its launcher does not export
`AGENT_STACKS_GATEWAY`.

## The harness

A stack runs exactly one agent. Three ways to name it:

| Form | Example | Behaviour |
| ------- | ------- | --------- |
| String | `harness = "claude";` | Resolved from the consumer's PATH at run time. |
| Binary path (string) | `harness = "${claude-code}/bin/claude";` | Pinned; the launcher puts that directory first on PATH. |
| Package | `harness = claude-code;` | Pinned, using `meta.mainProgram` for the agent name. |

"Pinned" only guarantees a closure when the path is a Nix store
path, as `${claude-code}/bin/claude` is. An arbitrary filesystem
path, such as `harness = "/usr/local/bin/claude"`, is accepted the
same way but is not reproducible: nothing ties the launcher to a
particular closure at that location.

The agent is identified by the binary's basename, matched against
`knownAdapters` in `lib/mk-agent-stack.nix`, which mirrors every name
`agent-stacks launch` takes: its agents (`Agent::ALL`) and its desktop
apps (`desktop::APPS`), joined by `supported_names` in the agent-stacks
repo's `crates/agent-stacks/src/launch/agent.rs`. They are
`agent-deck`, `claude`, `codex`, `opencode`, `opencode2`, `pi`,
`codex-desktop` and `claude-code-desktop`. A desktop app is named,
not pinned: `harness = "codex-desktop"`. Adding an agent there means
adding it here too, and to the flake's `stack-agents` check. There is
no table mapping package names to agent names.

A package without `meta.mainProgram` is rejected: pass the binary
path instead. Reading the package's `bin/` during evaluation would
force it to build, which the repo does not do.

For several agents over the same plugins, build several stacks and
install them into one environment.

### The harness's runtime

A pinned harness brings its own runtime. The agent CLIs in this set
are single binaries — `claude-code` and `agent-deck` are compiled,
`codex` is Rust, `opencode` and `pi` carry the tools they shell out to
(`ripgrep`, `fzf`, `fd`) in their own closures — so pinning the
package pins everything it runs on. Nothing here has to name an
interpreter, and a stack built on one machine runs the same runtime on
a machine that has never seen one.

That is a property of the harness package, not of `mkAgentStack`,
which cannot see a closure at evaluation time. It is checked where it
can be: the launcher execs `agent-stacks launch`, and that command warns
when the agent it resolved came from outside the Nix store. A pinned
stack is silent; an unpinned one says so on every run, naming the path
it found.

Two limits are deliberate:

- **An unpinned harness promises nothing.** `harness = "claude";` adds
  no PATH entry and puts no agent in the closure. The consumer's own
  `claude` runs, at whatever version they have. This is the
  convenient form, not the reproducible one, and is the wrong form
  for anything that has to run the same way twice.
- **PATH is prepended, not scrubbed.** The launcher puts the pinned
  harness first and leaves the rest of the consumer's PATH intact, so
  an agent that shells out to `git` — or to anything not in its own
  closure — gets the host's copy. That is the point of an agent: it
  works on the user's toolchain. It also means a stack's closure
  bounds the agent, not everything the agent can reach.

## Outputs

| Output | Contents |
| ------- | -------- |
| `out` | `share/agent-plugins/<plugin>/` for each plugin, plus `bin/<name>`. With models, `share/agent-models/<model>` links; with a gateway, `bin/<name>-gateway`. |

The stack carries no per-harness directories. Adapting plugins to
whatever the agent expects happens at launch, in `agent-stacks launch`,
so a stack does not need rebuilding when that wiring changes.

## Auditing a stack

A stack has no audit output
([ADR 0021](../decisions/0021-a-stack-has-no-audit-output.md)). It
had one, `bin/<name>-audit`, which ran `agent-stacks audit` on each
plugin of the stack. Audit the built stack with the CLI instead:

```sh
nix build .#my-stack
agent-stacks audit ./result
```

A built stack as the target needs agent-stacks 0.10.0 or later,
which also takes one plugin at a time:

```sh
agent-stacks audit ./result/share/agent-plugins/<name>
```

Either needs `skillspector` on PATH and network access to
`api.osv.dev`. The exit codes and `--json` output are documented in
the agent-stacks repo, `docs/reference/audit-command.md`.

Auditing this repository's plugins in CI, with each result kept
beside the package, is proposed separately (ADR 0022).

## What fails to evaluate

An invalid stack never builds:

- no `harness`
- a harness whose binary is not an agent agent-stacks can launch
- a `plugins` entry that did not come from `buildAgentPlugin`
- two plugins with the same name
- a harness package without `meta.mainProgram`
- a `harness` that is a Nix path literal, a list, or a number rather than
  a name, a binary path written as a string, or a package
- an `audit` argument, which was removed
- `modelRoles` that is not an attribute set, or a role or model in it
  that is not a string, is empty, or holds `,`, `=` or whitespace
- with `models`, a role naming a model the stack does not carry
- `modelSampling` that is not an attribute set of attribute sets
  holding only `temperature`, `topP`, `topK` and `minP`, each a
  number or `null`; a setting out of its range; with `models`, one
  naming a model the stack does not carry
- a `models` entry that did not come from `buildAgentModel`, or two
  models with the same name
- a `gateway` that is not a package with `passthru.agentGateway`
- with a `gateway`, a model in a format it does not load, or on none
  of its platforms

## Passthru

```nix
passthru.agentStack = {
  name;        # the stack's name
  adapter;     # the agent agent-stacks will launch
  harness;     # the harness as given: a name, a binary path, or a package
  agentStacks; # the agent-stacks package the scripts run, or null
  plugins;     # the plugin names in the stack
  modelRoles;  # the model each role names, as given; { } for none
  modelSampling; # each model's sampling settings, as given; { } for none
  models;      # the model names in the stack; [ ] for none
  gateway;     # the gateway package, or null
};
```

## Meta

```nix
meta = {
  description = "Agent stack ${name} (${adapter})";
  mainProgram = name;
  category = "agent-stack";
  platforms = lib.platforms.all;
};
```

`description` and `mainProgram` are derived from the stack's own
`name` and its resolved `adapter`, so they need no argument.
`category = "agent-stack"` marks the composed environment as its own
kind, distinct from `agent-plugin`, `agent` and `agent-tool` — a
stack is neither a plugin nor an agent, it is the two of them wired
together ([ADR 0014](../decisions/0014-generated-package-meta.md)).
`platforms = lib.platforms.all` for the same reason a plugin's does:
the stack's own files carry no architecture, and the harness and
plugins it composes bring their own platform lists.

Unlike `buildAgentPlugin`, which merges a caller-supplied `meta` over
its own defaults, `mkAgentStack` has no `meta` argument: all four
fields above are fixed, and a caller cannot override `description` or
add a `homepage` or `license`. That is a deliberate omission, not an
oversight: the one stack under `pkgs/` does not need one, so there
is no caller to serve. A `meta` formal can be added when one needs it.

## Stability

This is a public API. Nix users write it into their own repositories.
Argument names and meanings, and the output layout, do not change
without a deprecation period. New optional arguments may be added.
