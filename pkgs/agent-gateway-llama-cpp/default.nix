# agent-gateway-llama-cpp — llama.cpp's llama-server behind the
# agent-gateway contract (agent-stacks spec proposal 0002, section 7):
#
#   agent-gateway-llama-cpp describe
#   agent-gateway-llama-cpp check <model dir | model.json>...
#   agent-gateway-llama-cpp serve [--listen <host:port>] [<models dir>...] [-- <server args>]
#   agent-gateway-llama-cpp status --url <url>
#
# One package per inference server behind one contract, as the
# agent-sandbox-* packages are for sandboxes. `serve` links every GGUF
# in the models directories (by default AGENT_STACKS_MODELS_DIR, else
# $FLOX_ENV/share/agent-models) into a per-run state folder, writes a
# llama-server preset naming each by its model.json id, and runs
# llama-server in router mode over it: every model at one endpoint,
# loaded when a request names it. Borrowed models in the Hugging Face
# cache are served as llama-server serves them. SIGHUP re-reads the
# models directories and reloads the router's list. llama-server runs
# with --offline, so loading a model never asks the Hugging Face Hub
# for a newer revision or downloads one, and with --cors-origins
# localhost, so no web page can call the model, unless the server
# arguments or LLAMA_ARG_CORS_ORIGINS name origins.
#
# The llama-server is nixpkgs' llama-cpp, as this flake pins it: Metal
# on macOS, the CPU on Linux. With cudaSupport it is nixpkgs' CUDA build
# instead, for Linux only: agent-gateway-llama-cpp-cuda. The build runs
# the contract on the built command against that server, with a 1 MB
# GGUF, on the CPU, so the CUDA build passes it with no GPU or driver.
{
  lib,
  stdenvNoCC,
  fetchurl,
  python3,
  llama-cpp,
  jq,
  curl,
  coreutils,
  # llama.cpp built with CUDA. Its CUDA libraries are unfree (the CUDA
  # EULA), which the flake allows for this.
  cudaSupport ? false,
}:

let
  # A real model small enough for the build: llama.cpp's own CI model.
  stories260K = fetchurl {
    url = "https://huggingface.co/ggml-org/models/resolve/499bc8821c6b12b4e53c5bffcb21ec206f212d81/tinyllamas/stories260K.gguf";
    hash = "sha256-Jwy6G9UQn0LQM1D2BAYCRWBGTbFzwOOH2R8EJtO9JW0=";
  };
  # nixpkgs' CUDA build of llama.cpp. ggml loads its CUDA backend at
  # run time, from bin/libggml-cuda.so, and falls back to the CPU when
  # it does not load: no NVIDIA driver, as in the build sandbox.
  server = if cudaSupport then llama-cpp.override { cudaSupport = true; } else llama-cpp;
  # Where this set publishes it; llama-cpp itself builds for more. CUDA
  # is Linux only.
  platforms =
    if cudaSupport then [ "x86_64-linux" "aarch64-linux" ]
    else [ "aarch64-darwin" "x86_64-linux" "aarch64-linux" ];
  # The GPU backends llama-server is built with, which describe reports.
  # It runs on the CPU whatever this says. Per system: Metal is on for
  # nixpkgs' llama-cpp on macOS only.
  acceleration =
    if cudaSupport then [ "cuda" ]
    else lib.optional stdenvNoCC.hostPlatform.isDarwin "metal";
  # What llama-server loads. describe reports it, and mkAgentStack
  # checks a stack's models against it (ADR 0031).
  formats = [ "gguf" ];
in
stdenvNoCC.mkDerivation {
  pname = "agent-gateway-llama-cpp" + lib.optionalString cudaSupport "-cuda";
  # The gateway's own version is the server's: it carries nothing else
  # that changes.
  inherit (server) version;

  dontUnpack = true;

  installPhase = ''
    runHook preInstall
    mkdir -p $out/bin $out/libexec/agent-gateway-llama-cpp
    substitute ${./gateway.py} $out/libexec/agent-gateway-llama-cpp/gateway.py \
      --replace-fail '@llamaServer@' '${lib.getExe' server "llama-server"}' \
      --replace-fail '@version@' '${server.version}' \
      --replace-fail '@platforms@' '${builtins.toJSON platforms}' \
      --replace-fail '@acceleration@' '${builtins.toJSON acceleration}' \
      --replace-fail '@formats@' '${builtins.toJSON formats}'
    # The contract, shared with the other agent-gateway-* packages.
    cp ${../../lib/agent-gateway/agent_gateway.py} $out/libexec/agent-gateway-llama-cpp/agent_gateway.py
    cat >$out/bin/agent-gateway-llama-cpp <<EOF
    #!${stdenvNoCC.shell}
    exec ${lib.getExe python3} -I $out/libexec/agent-gateway-llama-cpp/gateway.py "\$@"
    EOF
    chmod +x $out/bin/agent-gateway-llama-cpp
    runHook postInstall
  '';

  # The contract, on the installed command, against the pinned server.
  doInstallCheck = true;
  nativeInstallCheckInputs = [ jq curl coreutils python3 ];
  installCheckPhase = ''
    runHook preInstallCheck
  '' + lib.optionalString cudaSupport ''
    # A CUDA build, not the CPU one under another name: the backend ggml
    # loads when a GPU is there.
    [ -e ${server}/bin/libggml-cuda.so ] || { echo "no libggml-cuda.so in ${server}/bin" >&2; exit 1; }
  '' + ''
    bash ${./contract-test.sh} $out/bin/agent-gateway-llama-cpp ${stories260K} \
      ${lib.escapeShellArg (builtins.toJSON platforms)} ${lib.escapeShellArg (builtins.toJSON acceleration)}
    runHook postInstallCheck
  '';
  # The contract test talks to llama-server on loopback.
  __darwinAllowLocalNetworking = true;

  passthru = {
    llama-cpp = server;
    # What a stack reads at evaluation, without building the gateway.
    agentGateway = { inherit formats platforms acceleration; };
  };

  meta = {
    description = "Model gateway that serves GGUF models with llama.cpp's llama-server"
      + lib.optionalString cudaSupport ", built with CUDA";
    license = lib.licenses.mit;
    mainProgram = "agent-gateway-llama-cpp";
    inherit platforms;
    # Supports an agent rather than being one. ADR 0014.
    category = "agent-tool";
  };
}
