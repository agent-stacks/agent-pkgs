# Name models by role through a router

A stack's `modelRoles` name the model each of its agent's roles runs
on. Name a model gateway's own IDs there, and moving a role to
another model means rebuilding the stack. Put a router in front of
the gateway instead, and the roles name the router's aliases, such as
`coder` and `fast`. Which model each alias reaches is the router's
config, and changing it changes nothing else.

`agent-gateway-litellm` is that router: the LiteLLM proxy behind the
same contract as `agent-gateway-llama-cpp` and `agent-gateway-omlx`.
To `agent-stacks launch` it is one more model gateway. It runs no
model itself; it lists the aliases its config names at `/v1/models`
and forwards each request to the model behind the alias.

This guide puts it in front of `agent-gateway-llama-cpp`, names its
aliases in a stack's roles, and moves a role to another model.

## 1. Run the backend gateway

Any gateway works. Here, llama.cpp serving two models downloaded with
`hf download` ([run-hugging-face-models.md](run-hugging-face-models.md)):

```sh
hf download Qwen/Qwen3-8B-GGUF Qwen3-8B-Q4_K_M.gguf
hf download Qwen/Qwen3-0.6B-GGUF Qwen3-0.6B-Q8_0.gguf
agent-gateway-llama-cpp serve
```

It listens at `http://127.0.0.1:9931/v1` and lists the models as
`Qwen/Qwen3-8B-GGUF:Q4_K_M` and `Qwen/Qwen3-0.6B-GGUF:Q8_0`.

## 2. Write the router's config

The config is LiteLLM's own `config.yaml`. Each `model_name` is an
alias the router lists, and its `litellm_params` say where requests
for it go:

```yaml
model_list:
  - model_name: coder
    litellm_params:
      model: hosted_vllm/Qwen/Qwen3-8B-GGUF:Q4_K_M
      api_base: http://127.0.0.1:9931/v1
      api_key: none
      use_chat_completions_api: true
    model_info:
      max_input_tokens: 40960
  - model_name: fast
    litellm_params:
      model: hosted_vllm/Qwen/Qwen3-0.6B-GGUF:Q8_0
      api_base: http://127.0.0.1:9931/v1
      api_key: none
      use_chat_completions_api: true
    model_info:
      max_input_tokens: 40960
router_settings:
  disable_cooldowns: true
```

- `hosted_vllm/<id>` forwards to an OpenAI-compatible server by the
  ID it lists. With `use_chat_completions_api`, LiteLLM turns every
  protocol an agent speaks into chat completions, so the backend
  needs to speak only that.
- `model_info.max_input_tokens` is the alias's context window.
  LiteLLM does not know a local model's, and the router's `status`
  reports this value to launch. Without it, launch guesses 32,768
  tokens and warns.
- `disable_cooldowns` keeps an alias served after a failed request.
  LiteLLM otherwise rests a backend that failed for a few seconds,
  and with one backend per alias that refuses every request.

### Provider keys

LiteLLM gets a provider's key from its environment only when the
config names it, as `os.environ/<NAME>`:

```yaml
    litellm_params:
      model: anthropic/claude-sonnet-4-5
      api_key: os.environ/ANTHROPIC_API_KEY
```

`serve` drops every other credential from the environment it starts
LiteLLM with: each `*_API_KEY`, and the rest named as LiteLLM names
them (`*_TOKEN`, `*_SECRET`, `*_CREDENTIALS`, AWS's and Google's), and
says which on standard error. With no master key, any program on this
machine may call the router, and LiteLLM's pass-through routes
(`/anthropic`, `/openai` and the like) would forward its requests with
your own keys; this LiteLLM has no setting that turns those routes off.
A key the config names is one those routes use too. Keeping keys out
of the environment altogether is separate, later work.

## 3. Run the router

```sh
agent-gateway-litellm serve -- --config router.yaml
```

Everything after `--` goes to LiteLLM unchanged, except `--host` and
`--port`, which `serve` refuses: `--listen <host>:<port>` chooses the
address. It listens at `http://127.0.0.1:4000/v1` and prints `ready`. On
loopback it needs no master key, as the other gateways need none. Off
loopback, LiteLLM refuses to start without `LITELLM_MASTER_KEY`. No
browser origin may call it unless `LITELLM_CORS_ORIGINS` names some.

## 4. Name the aliases in a stack

A stack with this gateway carries no models: the router loads none.
Its roles name the aliases:

```nix
mkAgentStack {
  name = "claude-routed";
  harness = claude-code;
  gateway = agent-gateway-litellm;
  modelRoles = {
    default = "coder";
    haiku = "fast";
  };
}
```

The launcher exports `AGENT_STACKS_GATEWAY` and
`AGENT_STACKS_MODEL_ROLES=default=coder,haiku=fast`. Launch asks the
router's `describe` where it listens, lists `coder` and `fast`, takes
their windows from its `status`, and starts Claude Code with `coder`
as its model and `fast` for its background tasks.

A Flox environment does the same with services and variables:

```toml
[services]
backend.command = "agent-gateway-llama-cpp serve"
router.command = "agent-gateway-litellm serve -- --config $FLOX_ENV_PROJECT/router.yaml"

[vars]
AGENT_STACKS_GATEWAY = "agent-gateway-litellm"
AGENT_STACKS_MODEL_ROLES = "default=coder,haiku=fast"
```

## 5. Move a role to another model

Edit the alias in `router.yaml`, for example to run `coder` on a model
you downloaded later, and restart the router. LiteLLM reads its config
only when it starts, so `SIGHUP` warns and keeps serving the old one:

```sh
flox services restart router
```

The stack, its roles and the agent's settings stay as they were: the
next launch runs `coder` on the new model.
