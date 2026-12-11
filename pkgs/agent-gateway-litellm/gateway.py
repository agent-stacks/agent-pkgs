"""agent-gateway-litellm: the LiteLLM proxy, a router, behind the
agent-gateway contract (agent-stacks spec proposal 0002, section 7).

The contract itself is agent_gateway.py, shared with the other
agent-gateway-* packages; this is what is particular to LiteLLM.

A router runs no model itself (proposal 0002, "Terms"). It serves the
model names its own configuration lists, each forwarded to a model
another gateway serves, and its routing rules are that configuration
(section 1). So this backend loads no format, every model directory
is skipped, and the config is LiteLLM's own, passed after `--`:

  agent-gateway-litellm serve -- --config router.yaml
"""

import json
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import agent_gateway as ag  # noqa: E402
from agent_gateway import Skip  # noqa: E402

# Filled in by the package build.
LITELLM = "@litellm@"
VERSION = "@version@"
PLATFORMS = json.loads("""@platforms@""")

NAME = "agent-gateway-litellm"
SERVER = "LiteLLM"
FORMATS = json.loads("""@formats@""")  # filled in, from passthru.agentGateway
# What the LiteLLM proxy serves itself, at these paths under /v1,
# whatever its backends speak: it translates the other two to chat
# completions for a backend that speaks only that.
PROTOCOLS = ["anthropic-messages", "openai-chat-completions", "open-responses"]
DEFAULT_PORT = 4000
DESCRIBE_EXTRA = {"router": True}
# 200 once the proxy takes requests; it asks no backend.
HEALTH_PATH = "/health/liveliness"


def check_files(d, m, mid):
    raise Skip("format", "LiteLLM is a router and runs no model files; "
               "serve the model with an inference server and name it in the router's config")


def prepare(state, models, host, server_args):
    """Nothing: LiteLLM reads its config, named in the server
    arguments, and no models directory."""


def command(state, host, port, server_args):
    env = dict(os.environ)
    # The model cost map ships inside LiteLLM; without this it is
    # fetched from GitHub at every start.
    env.setdefault("LITELLM_LOCAL_MODEL_COST_MAP", "True")
    # LiteLLM refuses to start with no master key. On loopback the
    # agents on this machine are its only callers, as they are of the
    # other gateways, and launch hands them no key; off loopback, or
    # with LITELLM_MASTER_KEY (or the config's master_key) set, LiteLLM
    # decides as it does.
    #
    # Loopback is decided from host, and host is also the --host
    # LiteLLM is started with, below: one value for both. serve refuses
    # a --host or --port among the server arguments (agent_gateway.py,
    # LISTEN_ARGS), so nothing after `--` can move LiteLLM off it.
    if ag.is_loopback(host) and not env.get("LITELLM_MASTER_KEY"):
        env.setdefault("LITELLM_DANGEROUSLY_PERMIT_WEAK_OR_UNSET_MASTER_KEY", "true")
    # No browser origin may call the model: LiteLLM allows every origin
    # unless LITELLM_CORS_ORIGINS names some. Its own origin is named,
    # so that its admin UI still works; a user who wants a browser
    # client names the origins in LITELLM_CORS_ORIGINS, which this then
    # leaves alone.
    if not env.get("LITELLM_CORS_ORIGINS", "").strip():
        env["LITELLM_CORS_ORIGINS"] = f"http://{'[' + host + ']' if ':' in host else host}:{port}"
    return [LITELLM, "--host", host, "--port", str(port)] + server_args, env


def reload(base, state, server_args):
    raise RuntimeError("LiteLLM reads its config only when it starts; "
                       "restart the gateway to apply a changed config")


def api_key():
    """The proxy's master key, when it has one, from LITELLM_MASTER_KEY:
    status runs apart from serve and sees only its own environment."""
    key = os.environ.get("LITELLM_MASTER_KEY")
    return {"Authorization": f"Bearer {key}"} if key else {}


def status(base):
    h = api_key()
    listed = ag.get_json(f"{base}/v1/models", h).get("data", [])
    # model_info is the config's own, merged over what LiteLLM knows of
    # the model it forwards to. A model it does not know, as a local
    # one is not, has the window only when the config gives it.
    try:
        info = ag.get_json(f"{base}/v1/model/info", h).get("data", [])
    except (OSError, ValueError):
        info = []
    windows = {}
    for e in info:
        mi = e.get("model_info") or {}
        n = mi.get("max_input_tokens") or mi.get("max_tokens")
        if isinstance(n, int) and not isinstance(n, bool) and e.get("model_name") not in windows:
            windows[e["model_name"]] = n
    # A router loads nothing: whether the model it forwards to is
    # loaded is for that model's own gateway to say.
    return [{"id": e["id"], "loaded": False, "contextLength": windows.get(e["id"])} for e in listed]


if __name__ == "__main__":
    ag.main(sys.modules[__name__])
