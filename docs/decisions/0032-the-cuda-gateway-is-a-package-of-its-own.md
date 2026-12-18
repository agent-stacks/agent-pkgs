# 0032. The CUDA gateway is a package of its own

Date: 2026-12-10

Status: Proposed

## Context

`agent-gateway-llama-cpp` runs nixpkgs' `llama-cpp`: Metal on macOS,
the CPU on Linux. A Linux machine with an NVIDIA GPU needs llama.cpp
built with CUDA, which nixpkgs builds as `llama-cpp.override {
cudaSupport = true; }`. Its CUDA libraries (`cuda_cudart`,
`libcublas`, `cccl` and the compiler that builds it) are under the
CUDA EULA, an unfree licence, and this flake's package set allowed
one unfree package by name, `agent-stacks-bin`.

nixpkgs builds llama.cpp with `GGML_BACKEND_DL`: the CUDA backend is
`bin/libggml-cuda.so`, loaded at run time, and llama-server falls
back to the CPU when it does not load, as on a machine with no NVIDIA
driver. A CUDA build is several times the closure of the CPU one, and
needs CUDA libraries nobody without the GPU wants.

The gateway contract lets a gateway add fields of its own to
`describe` (agent-stacks spec proposal 0002, appendix A).

## Decision

We will build the CUDA gateway as its own package,
`agent-gateway-llama-cpp-cuda`, for x86_64-linux and aarch64-linux.
It is `agent-gateway-llama-cpp` called with `cudaSupport = true`:
the same `gateway.py`, the same command name,
`agent-gateway-llama-cpp`, and the same contract test, run in its
build on the CPU. Its build also fails when the server has no
`libggml-cuda.so`.

Both packages report the GPU backends their server is built with as
`acceleration` in `describe` and in `passthru.agentGateway`:
`["metal"]` on macOS, `[]` for the CPU-only Linux build, `["cuda"]`
for the CUDA one.

The package set allows the CUDA EULA (`nvidiaCuda` and
`nvidiaCudaRedist`) besides `agent-stacks-bin`, by licence rather
than by name, as no other package here is under it.

## Consequences

- `+` A stack picks the GPU by its `gateway` argument; nothing else
  changes, and launch finds the gateway by the same command name.
- `+` The CUDA build is tested in the sandbox, without a GPU, on the
  same contract as the others.
- `+` Users without an NVIDIA GPU never fetch CUDA.
- `-` Hydra builds and the catalog publishes a package carrying
  NVIDIA's libraries. Their licence allows redistributing them with
  an application; that is ours to keep true.
- `-` `cache.nixos.org` has no CUDA builds. Where the CUDA community
  cache has no build of this exact llama.cpp, Hydra builds it from
  source, for every CUDA architecture nixpkgs targets, which takes
  hours.
- `-` The contract test cannot show the GPU is used; that needs a
  machine with one.
- `-` The two packages hold the same command and cannot be installed
  in one environment.
