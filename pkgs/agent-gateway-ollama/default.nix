# agent-gateway-ollama — Ollama behind the agent-gateway contract
# (agent-stacks spec proposal 0002, section 7):
#
#   agent-gateway-ollama describe
#   agent-gateway-ollama check <model dir | model.json>...
#   agent-gateway-ollama serve [--listen <host:port>] [<models dir>...] [-- <server args>]
#   agent-gateway-ollama status --url <url>
#
# The third gateway, sharing the contract module (lib/agent-gateway)
# with agent-gateway-llama-cpp and agent-gateway-omlx. Ollama reads
# models from its own store alone, so `serve` runs `ollama serve` over
# a per-run store and, once it answers, imports every GGUF in the
# models directories (by default AGENT_STACKS_MODELS_DIR, else
# $FLOX_ENV/share/agent-models) under its model.json id, and every
# GGUF in the Hugging Face cache as <owner>/<repo>:<QUANT>, as
# llama-server names it. An import is a link to the weights in the
# store's blobs, named by their sha256 (from model.json, the cache's
# blob name, or hashed), and a create from it: nothing is copied.
# SIGHUP re-reads both and imports or removes what changed. It never
# touches a blob a served model's manifest names: a new model with the
# same weights and settings as a served one is a copy of it, and one
# with other settings waits for a restart.
#
# Ollama runs with HOME and OLLAMA_MODELS in the per-run state, so the
# user's ~/.ollama is never read or written, and with cloud models
# off. Its own CORS rules apply, and the gateway cannot narrow them:
# Ollama 0.40 allows http(s) pages on localhost, 127.0.0.1 and 0.0.0.0
# at any port, app://, file://, tauri://, vscode-webview:// and
# vscode-file:// pages, and browser extensions (envconfig/config.go,
# server/routes.go). OLLAMA_ORIGINS adds origins to those; it cannot
# remove one. Any other web page is refused.
#
# describe, check and status need no server of the gateway's: status
# asks any Ollama, the user's own Ollama.app at the default port
# 11434 among them.
#
# The ollama is nixpkgs' as this flake pins it. The build runs the
# contract on the built command against it with a 1 MB GGUF.
{
  lib,
  stdenvNoCC,
  fetchurl,
  python3,
  ollama,
  jq,
  curl,
  coreutils,
}:

let
  # A real model small enough for the build: llama.cpp's own CI model.
  stories260K = fetchurl {
    url = "https://huggingface.co/ggml-org/models/resolve/499bc8821c6b12b4e53c5bffcb21ec206f212d81/tinyllamas/stories260K.gguf";
    hash = "sha256-Jwy6G9UQn0LQM1D2BAYCRWBGTbFzwOOH2R8EJtO9JW0=";
  };
  # Where this set publishes it; ollama itself builds for more.
  platforms = [ "aarch64-darwin" "x86_64-linux" "aarch64-linux" ];
  # What the gateway imports. describe reports it, and mkAgentStack
  # checks a stack's models against it (ADR 0031).
  formats = [ "gguf" ];
in
stdenvNoCC.mkDerivation {
  pname = "agent-gateway-ollama";
  # The gateway's own version is the server's: it carries nothing else
  # that changes.
  inherit (ollama) version;

  dontUnpack = true;

  installPhase = ''
    runHook preInstall
    mkdir -p $out/bin $out/libexec/agent-gateway-ollama
    substitute ${./gateway.py} $out/libexec/agent-gateway-ollama/gateway.py \
      --replace-fail '@ollama@' '${lib.getExe ollama}' \
      --replace-fail '@version@' '${ollama.version}' \
      --replace-fail '@platforms@' '${builtins.toJSON platforms}' \
      --replace-fail '@formats@' '${builtins.toJSON formats}'
    # The contract, shared with the other agent-gateway-* packages.
    cp ${../../lib/agent-gateway/agent_gateway.py} $out/libexec/agent-gateway-ollama/agent_gateway.py
    cat >$out/bin/agent-gateway-ollama <<EOF
    #!${stdenvNoCC.shell}
    exec ${lib.getExe python3} -I $out/libexec/agent-gateway-ollama/gateway.py "\$@"
    EOF
    chmod +x $out/bin/agent-gateway-ollama
    runHook postInstall
  '';

  # The contract, on the installed command, against the pinned server.
  doInstallCheck = true;
  nativeInstallCheckInputs = [ jq curl coreutils python3 ];
  installCheckPhase = ''
    runHook preInstallCheck
    bash ${./contract-test.sh} $out/bin/agent-gateway-ollama ${stories260K}
    runHook postInstallCheck
  '';
  # The contract test talks to Ollama on loopback.
  __darwinAllowLocalNetworking = true;

  passthru = {
    inherit ollama;
    # What a stack reads at evaluation, without building the gateway.
    agentGateway = { inherit formats platforms; };
  };

  meta = {
    description = "Model gateway that serves GGUF models with Ollama";
    license = lib.licenses.mit;
    mainProgram = "agent-gateway-ollama";
    inherit platforms;
    # Supports an agent rather than being one. ADR 0014.
    category = "agent-tool";
  };
}
