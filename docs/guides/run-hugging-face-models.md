# Run an agent on a model you downloaded

The quickest way to give an agent a local model is to download it
yourself with the Hugging Face CLI and point a model gateway at it.
The gateway reads the models where `hf download` puts them, the
Hugging Face cache, and serves them at one endpoint. `agent-stacks
launch` asks that endpoint which models it serves and hands them to
the agent.

Nothing here is built into a package: the model stays in your own
cache, and the agent-stacks spec calls it *borrowed*. A model built
into a stack is *carried*: [the stack that carries
one](#a-stack-that-carries-the-model) needs no download step at all.

This guide downloads a model, serves it, and starts Claude Code on
it.

Claude's desktop app, `claude-code-desktop`, does not use the local
model: use `claude` in a terminal, or `codex-desktop`.

## A stack that carries the model

`agent-stack-claude-qwen3-8b` is Claude Code with Qwen3 8B and the
gateway that serves it, built into one package. On a Mac with Apple
silicon it carries the MLX build of the model, 4-bit, served by
`agent-gateway-omlx`; on Linux the GGUF build, Q4_K_M, served by
`agent-gateway-llama-cpp`. Either is about 5 GB, fetched once when
the package is installed or built, and kept in the Nix store.

Install it with Flox, which takes it from the catalog:

```sh
flox install agent-stacks/agent-stack-claude-qwen3-8b
```

or with Nix:

```sh
nix profile install github:agent-stacks/agent-pkgs#agent-stack-claude-qwen3-8b
```

Either puts two commands on your `PATH`. Start the gateway and leave
it running:

```sh
claude-qwen3-8b-gateway
```

It prints `ready` once the model is served. Then, in another
terminal:

```sh
claude-qwen3-8b
```

The launcher names the gateway to `agent-stacks launch`, which asks
it where it listens and starts Claude Code with Qwen3 8B as its
model. Nothing is downloaded with `hf`, and no URL is passed. Without
installing anything, `nix build
github:agent-stacks/agent-pkgs#agent-stack-claude-qwen3-8b` gives the
same two commands under `./result/bin/`.

The gateway also serves what is in your Hugging Face cache, as in the
steps below, so a model you downloaded yourself is listed beside the
carried one. To build a stack of your own that carries another model,
see `models` and `gateway` in the [mkAgentStack
reference](../reference/mk-agent-stack.md#models-and-the-gateway).

The rest of this guide is the borrowed path: a model you download
yourself.

## Prerequisites

- Nix with flakes enabled, as in the [README](../../README.md#prerequisites).
- The Hugging Face CLI, `hf`. Any install works; with Nix:

  ```sh
  nix shell nixpkgs#python3Packages.huggingface-hub
  ```

- For `agent-gateway-omlx`: a Mac with Apple silicon and macOS 15 or
  later. `agent-gateway-llama-cpp` and `agent-gateway-ollama` run on
  macOS and Linux, and `agent-gateway-llama-cpp-cuda` on Linux with an
  NVIDIA GPU.
- `agent-stacks` 0.10.0-331 or later, for step 3: the build this set
  pins as `.#agent-stacks` is one. Launch finds a model gateway from
  that build on; older ones have no `--model-url` and do not read
  `AGENT_STACKS_MODEL_URL` or `AGENT_STACKS_GATEWAY`.

## 1. Download a model

Pick the format your gateway serves:

| Gateway | Format | Example repository |
| ------- | ------ | ------------------ |
| `agent-gateway-llama-cpp` | GGUF | `Qwen/Qwen3-8B-GGUF` |
| `agent-gateway-omlx` | MLX | `mlx-community/Qwen3-8B-4bit` |
| `agent-gateway-ollama` | GGUF | `Qwen/Qwen3-8B-GGUF` |

A GGUF repository usually holds one file per quantisation. Name the
one you want, or `hf download` fetches all of them:

```sh
hf download Qwen/Qwen3-8B-GGUF Qwen3-8B-Q4_K_M.gguf
```

An MLX repository is one model, so download all of it:

```sh
hf download mlx-community/Qwen3-8B-4bit
```

Either is about 5 GB.

### How big a model the agent needs

Claude Code sends about 10,000 tokens of its own instructions and
tool definitions before any work, and asks for long answers. Launch
does not offer it a model with a context window under 32,000 tokens,
and warns about one under 64,000. Below roughly 7B parameters a model
also loses track of a prompt that size: it starts, then answers with
pieces of the system prompt instead of the request.

| Use | Model | Download | Context window |
| --- | ----- | -------- | -------------- |
| Claude Code, smallest that works | Qwen3 8B, 4-bit | about 5 GB | 40,960 |
| Claude Code, with room (32 GB Mac or more) | Qwen3-Coder 30B-A3B, 4-bit | about 17 GB | 262,144 |
| Does the gateway start? | Qwen2.5 0.5B or Qwen3 0.6B | under 1 GB | 32,768 to 40,960 |

The second is `unsloth/Qwen3-Coder-30B-A3B-Instruct-GGUF` (file
`Qwen3-Coder-30B-A3B-Instruct-Q4_K_M.gguf`) or
`mlx-community/Qwen3-Coder-30B-A3B-Instruct-4bit`. The tiny models
are for checking that the gateway serves and launch finds it, not for
work. Agents with a smaller prompt cope better with small models: pi
sends about 1,700 tokens and opencode about 8,000, against Claude
Code's 10,000 and its tools. The figures are in agent-stacks'
[model gateway reference](https://github.com/agent-stacks/agent-stacks-cli/blob/main/docs/reference/model-gateway.md#what-the-agent-needs).

Both land in the Hugging Face cache: `HF_HUB_CACHE` when it is set,
else `HF_HOME/hub`, else `~/.cache/huggingface/hub`.

A gated repository, such as Meta's or Google's, needs you to accept
its terms on its page and download with your token: `hf auth login`,
or `HF_TOKEN` in the environment. Only the download needs the token.
The gateway reads the files from the cache and never needs it.

## 2. Start the gateway

Install the gateway into your profile, so that its command is on your
`PATH` in every shell, where `agent-stacks launch` finds it too:

```sh
nix profile install github:agent-stacks/agent-pkgs#agent-gateway-llama-cpp
```

With no models directory named, `serve` serves what is in the cache:

```sh
agent-gateway-llama-cpp serve
```

It prints `ready` once the server takes requests, and its log names
the cache it reads:

```text
agent-gateway-llama-cpp: serving 0 model(s) from no models directory; borrowed models from the Hugging Face cache at /Users/you/.cache/huggingface/hub too
ready
```

The "0 model(s)" are the carried ones; borrowed models are listed by
the server itself. With a Flox environment active, the gateway looks
for carried models in its `share/agent-models`, as a stack keeps
them. An environment that is not a stack has none, and the log says
so in passing:

```text
agent-gateway-llama-cpp: no carried models (/Users/you/.flox/run/…/share/agent-models does not exist)
```

A models directory you name, on the command line or in
`AGENT_STACKS_MODELS_DIR`, that does not exist is a warning instead.

Ask the gateway what it serves:

```sh
curl -s http://127.0.0.1:9931/v1/models | jq -r '.data[].id'
```

```text
Qwen/Qwen3-8B-GGUF:Q4_K_M
```

`agent-gateway-omlx` is the same, at port 8000:

```sh
nix profile install github:agent-stacks/agent-pkgs#agent-gateway-omlx
agent-gateway-omlx serve
curl -s http://127.0.0.1:8000/v1/models | jq -r '.data[].id'
```

```text
mlx-community--Qwen3-8B-4bit
```

`agent-gateway-ollama` serves the same GGUF files with Ollama, at
Ollama's own port, 11434:

```sh
nix profile install github:agent-stacks/agent-pkgs#agent-gateway-ollama
agent-gateway-ollama serve
curl -s http://127.0.0.1:11434/v1/models | jq -r '.data[].id'
```

```text
Qwen/Qwen3-8B-GGUF:Q4_K_M
```

Ollama reads models from its own store alone, so the gateway imports
each GGUF into a store of its own before it says it is ready: a link
to the file in the cache, named by its sha256, and an `ollama create`
from it. Nothing is copied. The cache names each file by its sha256,
so the gateway hashes a file only when it does not (a model in a
folder of your own). When Ollama.app already runs on 11434, `serve`
cannot listen there: stop the app, or pass `--listen
127.0.0.1:<port>`. Launch can use the app as it is, with the models
it holds ([below](#ollama-you-already-run)).

Leave the gateway running in its own terminal. A model you download
while it runs is listed once you send it `SIGHUP`
(`kill -HUP <pid>`), or after a restart.

### On Linux with an NVIDIA GPU

`agent-gateway-llama-cpp` on Linux runs on the CPU.
`agent-gateway-llama-cpp-cuda` is the same gateway, with the same
command, over llama.cpp built with CUDA, for x86_64-linux and
aarch64-linux. Install one or the other, not both:

```sh
nix profile install github:agent-stacks/agent-pkgs#agent-gateway-llama-cpp-cuda
agent-gateway-llama-cpp describe | jq -c .acceleration
```

```text
["cuda"]
```

`acceleration` names the GPU backends the server is built with:
`["metal"]` on macOS, `[]` for the CPU build on Linux. The CUDA build
offloads to the GPU when it finds the NVIDIA driver's `libcuda.so.1`,
and otherwise runs on the CPU. On NixOS the driver is found in
`/run/opengl-driver/lib`, with `hardware.nvidia` set up. A Flox
environment finds it on other distributions, with its CUDA detection
on. Without either, a program from Nix does not look in the system's
library directories, and runs on the CPU. llama-server's log, on the
gateway's standard error, names the CUDA devices it found.

The CUDA libraries it carries are NVIDIA's, under the CUDA EULA.

### Browsers and API keys

Both gateways listen on `127.0.0.1` only, and allow no browser
origin: a web page open in your browser cannot call the model. Both
servers would allow every origin by default; the gateways close that.
llama-server refuses a request whose `Origin` is not its own, and
oMLX answers without `Access-Control-Allow-Origin`, so the browser
blocks it. Agents are not browsers, send no `Origin`, and are not
affected.

To let a browser client in, name its origins:

```sh
agent-gateway-llama-cpp serve -- --cors-origins https://chat.example.com
AGENT_GATEWAY_OMLX_CORS_ORIGINS=https://chat.example.com agent-gateway-omlx serve
OLLAMA_ORIGINS=https://chat.example.com agent-gateway-ollama serve
```

Ollama's gateway keeps Ollama's own rules, which it cannot narrow.
Ollama refuses a web page on any other site, but always allows pages
on `localhost`, `127.0.0.1` and `0.0.0.0` at any port, `app://`,
`file://`, `tauri://`, `vscode-webview://` and `vscode-file://`
pages, and browser extensions. So an HTML file opened from disk, or
an extension you installed, can call a model it serves.
`OLLAMA_ORIGINS` adds origins to that list and cannot remove one.
Ollama takes no API key.

llama-server also reads `LLAMA_ARG_CORS_ORIGINS`. oMLX has no flag or
variable for it, so the gateway's own variable sets it.

On `127.0.0.1` with no browser origin allowed, no API key is needed.
llama-server started with its defaults warns `no API key is set and
CORS allows all origins`; started by the gateway it does not, as its
CORS is closed. llama-server takes a key as `agent-gateway-llama-cpp
serve -- --api-key <key>`, but launch hands an agent no real key
(at most the placeholder `agent-stacks`, and codex none), so an
agent it starts is then refused.

To give oMLX an API key, set `OMLX_API_KEY` in the environment of
`serve` and of every `status` call, launch's included. Passing it as
`agent-gateway-omlx serve -- --api-key <key>` is not supported:
`status` reads the key only from `OMLX_API_KEY`, and fails without
it.

## 3. Launch an agent

Tell `agent-stacks launch` where the gateway is:

```sh
agent-stacks launch --model-url http://127.0.0.1:9931/v1 claude
```

or set `AGENT_STACKS_MODEL_URL=http://127.0.0.1:9931/v1` once in
your shell. Launch says which models it found and marks each one
borrowed, and warns that 40,960 tokens is in Claude Code's warning
band:

```text
note: model gateway http://127.0.0.1:9931/v1 (from --model-url), claude talks anthropic-messages: Qwen/Qwen3-8B-GGUF:Q4_K_M (borrowed)
warning: model may not suit claude: Qwen/Qwen3-8B-GGUF:Q4_K_M: 40,960-token context; Claude Code works in it, but with 64,000 or more it compacts less often
```

To have it say where in the cache each one is, name the gateway's
command in `AGENT_STACKS_GATEWAY`; launch finds it on `PATH`, where
step 2 installed it. Launch then asks the gateway's `status`, which
reports each borrowed model's `path`: the file llama.cpp loads, or
the snapshot directory oMLX loads:

```sh
AGENT_STACKS_GATEWAY=agent-gateway-llama-cpp \
  agent-stacks launch --model-url http://127.0.0.1:9931/v1 claude
```

```text
note: model gateway http://127.0.0.1:9931/v1 (from --model-url), claude talks anthropic-messages: Qwen/Qwen3-8B-GGUF:Q4_K_M (borrowed from /Users/you/.cache/huggingface/hub/models--Qwen--Qwen3-8B-GGUF/snapshots/…/Qwen3-8B-Q4_K_M.gguf)
```

`AGENT_STACKS_GATEWAY` alone is also enough: without `--model-url`,
launch asks the gateway's `describe` for its port.

For a model llama.cpp has not loaded yet, `status` looks the file up
in the cache it sees itself, so run it with the same `HF_HUB_CACHE`
or `LLAMA_CACHE` as `serve`; without the file there, it names no path.

With several models in the cache, `--default-model <id>` picks the
one the agent starts with. Launch hides a model whose context window
is too small for the agent, and warns about one that is tight; the
rules are in agent-stacks'
[model gateway reference](https://github.com/agent-stacks/agent-stacks-cli/blob/main/docs/reference/model-gateway.md).

The other agents take the same flags: `codex`, `opencode`,
`opencode2`, `pi` and `agent-deck`, and the `codex-desktop` app.
Each talks the protocols that reference lists, and launch stops when
the gateway speaks none of them.

## Models in a folder of your own

To keep models somewhere other than the default cache, download them
into a cache of their own and point the gateway at it with the same
variable the Hugging Face tools use:

```sh
hf download --cache-dir /models/hf Qwen/Qwen3-8B-GGUF Qwen3-8B-Q4_K_M.gguf
HF_HUB_CACHE=/models/hf agent-gateway-llama-cpp serve
```

Exporting `HF_HUB_CACHE=/models/hf` for both commands does the same,
and `HF_HOME` moves the whole Hugging Face directory, with the cache
in its `hub/`. A gateway reads one cache: that one, in place of the
default.

The folder must be a Hugging Face cache, which is what `--cache-dir`
and `HF_HUB_CACHE` write. `hf download --local-dir` writes plain
files with no cache around them, and no gateway reads those.

`agent-gateway-llama-cpp` reads `LLAMA_CACHE` before `HF_HUB_CACHE`,
as llama.cpp does. If you set it for llama.cpp before, unset it or
point it at the same folder.

## Which models each gateway lists

The two gateways can share one cache. Each lists only what its server
loads:

| Gateway | Lists | Model ID |
| ------- | ----- | -------- |
| `agent-gateway-llama-cpp` | Every `.gguf` whose name ends in a `-` or `.` part, taken as its quantisation (`-Q4_K_M`, `-f16`), one entry each; a split model by its first part; no `mmproj` files | `<owner>/<repo>:<QUANT>`, such as `Qwen/Qwen2.5-0.5B-Instruct-GGUF:Q4_K_M` |
| `agent-gateway-omlx` | Every repository with a `config.json` and `model*.safetensors` that is MLX: its weights say so in their metadata, or its name is under `mlx-community/` or has `mlx` as a word | `<owner>--<repo>`, such as `mlx-community--Qwen3-0.6B-4bit` |
| `agent-gateway-ollama` | What `agent-gateway-llama-cpp` lists, named as it names it, less a name Ollama cannot take (an owner with a `.`) | `<owner>/<repo>:<QUANT>`, as llama.cpp's |

So a GGUF repository with two quantisations downloaded is two models,
`…:Q4_K_M` and `…:Q8_0`; the repository without a quantisation is
not a model ID. A GGUF named with no `-` or `.` part, such as
`model.gguf`, is not listed. oMLX would see GGUF repositories too,
and runs them only through an engine that is not packaged, so
`agent-gateway-omlx` hands oMLX the cache's other repositories alone:
a GGUF can be neither listed nor oMLX's default model. llama.cpp
passes over MLX repositories itself. A plain Hugging Face model in
safetensors, such as
`Qwen/Qwen3-0.6B`, is not listed by either; download its MLX
conversion instead.

Each gateway reads the snapshot the repository's `refs/main` names,
which is what `hf download` updates. A model downloaded with
`--revision <commit>` alone has no such ref: llama.cpp skips it, and
oMLX takes the newest snapshot.

## The network

No gateway downloads a model. `agent-gateway-omlx` and
`agent-gateway-ollama` load borrowed models from the cache and ask the
Hub nothing. `agent-gateway-llama-cpp` runs llama-server with
`--offline`, which the router hands to every model it loads: a
borrowed model is loaded from the snapshot the cache holds, and the
Hub is not asked for a newer revision or for a missing file. Models
come from the stack or from your own `hf download`; to move a borrowed
model to a newer revision, `hf download` it again and restart the
gateway.

## In a sandbox

With `--sandbox`, launch tells the sandbox where the gateway listens,
and the sandbox opens it for the agent. How much it opens depends on
the sandbox, when the gateway is on this machine:

| Sandbox | macOS | Linux |
| ------- | ----- | ----- |
| `agent-sandbox-nono` | The gateway's port | The gateway's port |
| `agent-sandbox-srt` | All of loopback | Nothing |

srt has no rule for one loopback port. On macOS it turns
`allowLocalBinding` on, which lets the agent reach every service on
this machine, and says so on stderr at every launch; on Linux the agent
cannot reach the gateway at all. When the agent should reach the
gateway and no other service on this machine, use nono:

```sh
agent-stacks launch --sandbox nono --model-url http://127.0.0.1:9931/v1 claude
```

A gateway on another machine is opened on its host alone in either:
srt holds it to its port, nono opens that host on every port.

The built `claude-qwen3-8b` takes no `--sandbox`: it hands every
argument to Claude Code. It also skips the `stack.json` of the project
you run it in, a sandbox that file names included. To run it in a
sandbox, name in `AGENT_STACKS_STACK_FILE` a `stack.json` that sets
only the sandbox and its `sandbox-options`, as the reference's example
does. A file that also sets a `model-url` or a `default-model` sends
Claude Code to that model instead of the carried Qwen3 8B, or stops
the launch when it is not served. The variable stays set for the whole
session, so a launch inside it, in another project, reads this file
instead of its own and says nothing about the one it skips
([mkAgentStack reference](../reference/mk-agent-stack.md#a-projects-stackjson)).

## Where oMLX keeps its files

oMLX keeps its settings, logs and the like under a base folder,
`~/.omlx` on its own. `agent-gateway-omlx` gives it a fresh one in
the temporary folder each run, with `HOME` there too, and deletes it
on exit. Your `~/.omlx` is never read or written. oMLX's log says
`Published ~/.omlx/bin/omlx-cluster-python`; that `~` is the
temporary `HOME`, not yours.

Its paged SSD cache, which keeps the attention state of prompts it
has seen so that a repeated prefix is not computed again, is the one
thing kept between runs: in
`$XDG_CACHE_HOME/agent-gateway-omlx/ssd-cache`, by default
`~/.cache/agent-gateway-omlx/ssd-cache`. oMLX on its own would let
it grow to half the free disk. The gateway caps it at 16 GB, or a
tenth of the free disk when that is less: an agent's prompt with a
7B to 8B model is 1 to 5 GB of cache, so that keeps a few. oMLX
evicts the oldest entries at the cap. To change either, use oMLX's
own variables or flags:

```sh
OMLX_SSD_CACHE_MAX_SIZE=64GB agent-gateway-omlx serve
agent-gateway-omlx serve -- --paged-ssd-cache-dir /Volumes/fast/omlx-cache
agent-gateway-omlx serve -- --no-cache
```

## Where Ollama keeps its files

`agent-gateway-ollama` runs Ollama with its store (`OLLAMA_MODELS`)
and `HOME` in a fresh temporary folder each run, and deletes it on
exit. Your `~/.ollama`, and the models you pulled into it, are never
read or written, and Ollama's cloud models are off. The store holds
links to the weights in the cache or the Nix store, and the
manifests Ollama writes; Ollama's `create` reads only a GGUF's header,
and the gateway hands it that, so not even the times of the files in
your cache change.

A model's context window is the `config.contextLength` its
`model.json` gives, set as its `num_ctx`. A borrowed model has none,
and Ollama picks one when it loads it, by the memory it finds (4,096
tokens under 24 GB of GPU memory, 32,768 under 48 GB, else 262,144;
never more than the model was trained for). `OLLAMA_CONTEXT_LENGTH`
in `serve`'s environment sets it for every model. Until a model is
loaded, `status` says no window for it, and launch takes 32,768 with
a warning.

## Ollama you already run

`agent-gateway-ollama`'s `describe` and `status` need no server of
the gateway's: with Ollama.app running on 11434, launch finds it when
the gateway is named and nothing else names a URL, and `status`
reports what the app runs:

```sh
AGENT_STACKS_GATEWAY=agent-gateway-ollama agent-stacks launch claude
```

Launch offers the models the app holds, by the names the app lists,
such as `qwen3:8b`. The app reads only its own store, so a model in
the Hugging Face cache is not among them until you import it into
the app, or run `agent-gateway-ollama serve` on another port.
