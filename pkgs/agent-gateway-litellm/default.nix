# agent-gateway-litellm — the LiteLLM proxy, a router, behind the
# agent-gateway contract (agent-stacks spec proposal 0002, section 7):
#
#   agent-gateway-litellm describe
#   agent-gateway-litellm check <model dir | model.json>...
#   agent-gateway-litellm serve [--listen <host:port>] [<models dir>...] [-- <server args>]
#   agent-gateway-litellm status --url <url>
#
# A router is a model gateway like any other (proposal 0002, section
# 1): it runs no model, and forwards each request to a model another
# gateway serves, such as agent-gateway-llama-cpp or
# agent-gateway-omlx. Its routing rules are its own configuration,
# LiteLLM's config.yaml, passed after `--`:
#
#   agent-gateway-litellm serve -- --config router.yaml
#
# Each `model_name` in the config is a model the router lists at
# /v1/models and serves under that name, an alias such as `coder` or
# `fast` that a stack's modelRoles can name. Moving a role to another
# model is a change to the config alone. LiteLLM reads the config only
# when it starts: a changed config needs a restart, and SIGHUP warns so.
#
# It loads no format, so `check` skips every model with files, and a
# stack with this gateway carries no models. On loopback it starts with
# no master key, as the other gateways need none; off loopback LiteLLM
# refuses to start without one. No browser origin may call it unless
# LITELLM_CORS_ORIGINS names some. LiteLLM gets no provider credential
# from the environment unless its config names it (os.environ/<NAME>),
# so that its pass-through routes cannot forward the user's own keys.
#
# The LiteLLM is nixpkgs' litellm, as this flake pins it. The build
# runs the contract on the built command against it, in front of a
# fake backend that speaks only chat completions.
{
  lib,
  stdenvNoCC,
  python3,
  litellm,
  cacert,
  jq,
  curl,
  coreutils,
}:

let
  # Where this set publishes it.
  platforms = [ "aarch64-darwin" "x86_64-linux" "aarch64-linux" ];
  # A router loads no model files. describe reports it, and
  # mkAgentStack checks a stack's models against it (ADR 0031): a
  # stack with this gateway carries none.
  formats = [ ];
in
stdenvNoCC.mkDerivation {
  pname = "agent-gateway-litellm";
  # The gateway's own version is the server's: it carries nothing else
  # that changes.
  inherit (litellm) version;

  dontUnpack = true;

  installPhase = ''
    runHook preInstall
    mkdir -p $out/bin $out/libexec/agent-gateway-litellm
    substitute ${./gateway.py} $out/libexec/agent-gateway-litellm/gateway.py \
      --replace-fail '@litellm@' '${lib.getExe' litellm "litellm"}' \
      --replace-fail '@version@' '${litellm.version}' \
      --replace-fail '@platforms@' '${builtins.toJSON platforms}' \
      --replace-fail '@formats@' '${builtins.toJSON formats}'
    # The contract, shared with the other agent-gateway-* packages.
    cp ${../../lib/agent-gateway/agent_gateway.py} $out/libexec/agent-gateway-litellm/agent_gateway.py
    cat >$out/bin/agent-gateway-litellm <<EOF
    #!${stdenvNoCC.shell}
    exec ${lib.getExe python3} -I $out/libexec/agent-gateway-litellm/gateway.py "\$@"
    EOF
    chmod +x $out/bin/agent-gateway-litellm
    runHook postInstall
  '';

  # The contract, on the installed command, against the pinned LiteLLM.
  doInstallCheck = true;
  nativeInstallCheckInputs = [ jq curl coreutils python3 ];
  installCheckPhase = ''
    runHook preInstallCheck
    # The build's SSL_CERT_FILE names no file, and LiteLLM's HTTP
    # client reads it at its start.
    export SSL_CERT_FILE=${cacert}/etc/ssl/certs/ca-bundle.crt
    bash ${./contract-test.sh} $out/bin/agent-gateway-litellm ${./fake-backend.py}
    runHook postInstallCheck
  '';
  # The contract test talks to LiteLLM and its backend on loopback.
  __darwinAllowLocalNetworking = true;

  passthru = {
    inherit litellm;
    # What a stack reads at evaluation, without building the gateway.
    agentGateway = { inherit formats platforms; };
  };

  meta = {
    description = "Model gateway that routes model aliases to other gateways with the LiteLLM proxy";
    license = lib.licenses.mit;
    mainProgram = "agent-gateway-litellm";
    inherit platforms;
    # Supports an agent rather than being one. ADR 0014.
    category = "agent-tool";
  };
}
