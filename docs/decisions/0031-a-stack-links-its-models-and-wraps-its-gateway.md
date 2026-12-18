# 0031. A stack links its models and wraps its gateway

Date: 2026-12-02

Status: Accepted

## Context

`buildAgentModel` builds a model into `share/agent-models/<name>/`
(agent-stacks ADR 0051), and the `agent-gateway-*` packages serve
every model in such a directory behind one contract (agent-stacks
spec proposal 0002, section 7). `mkAgentStack` took `modelRoles`, the
model each of the agent's roles runs on, but no models and no
gateway, so a stack could name a model it did not carry, and its
reference said the check waited for a `models` argument.

agent-stacks launch already expects what a stack with models would
give it (agent-stacks ADR 0048): the stack's models under its
`share/agent-models/`, the gateway package's own binary in
`AGENT_STACKS_GATEWAY`, which it runs for `describe` and `status`,
and a `bin/<stack>-gateway` beside the share directory to name when
nothing answers. The launcher never starts the gateway.

A model the gateway cannot load is found today only when the gateway
runs: its `check` skips the model with a format or platform reason,
and launch or doctor reports it. The gateway packages had no way to
say what they load without being built and run.

## Decision

We will give `mkAgentStack` two arguments, `models` and `gateway`.

- `models` is a list of packages built by `buildAgentModel`. Each is
  linked, never copied, as `share/agent-models/<name>`, pointing at
  the model package's own directory.
- `gateway` is an `agent-gateway-*` package. The stack gains
  `bin/<stack>-gateway`, which runs the package's `serve` with the
  stack's `share/agent-models/` as its models directory and passes
  every other argument through. The launcher exports
  `AGENT_STACKS_GATEWAY`, the package's own binary, and does not
  start the gateway.

Each gateway package states what it loads as
`passthru.agentGateway = { formats; platforms; }`. The same values are
substituted into its `gateway.py`, so `describe` and the passthru
cannot disagree.

Evaluation refuses:

- a `models` entry without `passthru.agentModel`, and two models with
  the same name;
- a `gateway` that is not a package with `passthru.agentGateway`;
- with a gateway, a model whose format the gateway does not load, or
  whose `meta.platforms` holds none of the gateway's platforms. The
  message names the stack, the model, the gateway and the mismatch;
- with `models`, a `modelRoles` entry naming a model the stack does
  not carry, by name or ID.

A model's format is known at evaluation when its call names `format`
or one of its files is a `.gguf`. Safetensors weights are `mlx` or
plain `safetensors` by their `config.json`, which evaluation would
have to build the model to read, so for such a model the stack's
build reads `model.json` and fails with the same message. A remote
model, one with an endpoint and no files, is linked and not checked:
the gateway does not serve it.

Without `models` and `gateway`, the stack is the same derivation as
before: every addition is behind a condition, and the existing stack
checks keep their derivation paths. The `stack-models` check builds a
stack with a model from `buildAgentModel` over a 145-byte GGUF header
kept in `tests/mk-agent-stack/`, and a gateway that prints its
arguments, and asserts each refusal.

## Consequences

- `+` A stack is the whole local-model setup: the agent, its plugins,
  its models and the command that serves them, in one closure.
- `+` A model the gateway cannot load fails the stack's evaluation,
  not the user's first launch.
- `+` A model is in the store once however many stacks carry it.
- `+` The role check the reference deferred is done.
- `-` A stack with `models` cannot also name a borrowed model, one the
  gateway finds in the Hugging Face cache, in `modelRoles`. A stack
  that runs on borrowed models carries no `models`.
- `-` A safetensors model without `format` in its call is checked at
  build, not at evaluation.
- `-` A gateway from elsewhere needs `passthru.agentGateway` to be
  accepted.

## Amended 2026-12-03

A stack with a `gateway` and no `models`, one that runs on borrowed
models, sends its agent to that gateway only with an agent-stacks
build that makes `AGENT_STACKS_GATEWAY` a model source. With an older
build, only `AGENT_STACKS_MODEL_URL` or a model flag does. The
decision is unchanged.

## Amended 2026-12-18

Every stack's launcher now exports `AGENT_STACKS_STACK_FILE` (see
[the mkAgentStack reference](../reference/mk-agent-stack.md#a-projects-stackjson)),
so a stack without `models` and `gateway` is no longer the same
derivation as before this record, and the stack checks' derivation
paths changed with it. What this record adds is still behind a
condition. The decision is unchanged.
