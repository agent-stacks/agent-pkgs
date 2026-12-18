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
import re
import sys
from pathlib import Path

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


# What a provider credential in LiteLLM's environment is named: every
# one LiteLLM reads (litellm/, its get_secret and os.environ calls) is
# <PROVIDER>_API_KEY or ends so, as AWS's, Azure's, Google's and Hugging
# Face's do: _KEY, _KEY_ID, _APIKEY, _TOKEN, _SECRET, _PASSWORD,
# _CREDENTIALS, or a file of one (_TOKEN_FILE, _AUTH_FILE).
CREDENTIAL_RE = re.compile(
    r"(?:^|_)(?:KEY|KEY_ID|APIKEY|ZENAPIKEY|TOKEN|SECRET|PASSWORD|CREDENTIALS?)(?:_FILE)?$|_AUTH_FILE$")
# LiteLLM's own keys, which guard the proxy rather than open a provider.
OWN_KEYS = ("LITELLM_MASTER_KEY", "LITELLM_SALT_KEY")
# How a LiteLLM config names an environment variable.
CONFIG_ENV_RE = re.compile(r"os\.environ/([A-Za-z_][A-Za-z0-9_]*)")


def config_path(server_args):
    """The config LiteLLM is given: --config <path>, --config=<path>,
    -c <path> or -c<path>. None when it is given none."""
    for i, a in enumerate(server_args):
        if a in ("--config", "-c"):
            return server_args[i + 1] if i + 1 < len(server_args) else None
        if a.startswith("--config="):
            return a.split("=", 1)[1]
        if a.startswith("-c") and not a.startswith("--"):
            return a[2:]
    return None


def named_by_config(server_args):
    """The environment variables the config names (os.environ/<NAME>).
    None that it cannot read, which LiteLLM then reports itself."""
    path = config_path(server_args)
    if not path:
        return set()
    try:
        return set(CONFIG_ENV_RE.findall(Path(path).read_text(encoding="utf-8")))
    except (OSError, UnicodeDecodeError):
        return set()


def drop_credentials(env, server_args):
    """env without the provider credentials the config does not name.

    LiteLLM reads a provider's key from its environment where its
    config gives none, and its pass-through routes (/anthropic,
    /openai, /bedrock, ...) forward requests upstream with it. The
    version this pins has no setting that turns those routes off, and
    with no master key every local caller may use them. So LiteLLM
    gets only the keys its config names: those it routes with."""
    named = named_by_config(server_args)
    dropped = sorted(k for k in env if CREDENTIAL_RE.search(k) and k not in OWN_KEYS and k not in named)
    for k in dropped:
        del env[k]
    if dropped:
        ag.log(f"not handing LiteLLM {', '.join(dropped)}: its config names none of them")
    return env


def check_files(d, m, mid):
    raise Skip("format", "LiteLLM is a router and runs no model files; "
               "serve the model with an inference server and name it in the router's config")


def prepare(state, models, host, server_args):
    """Nothing: LiteLLM reads its config, named in the server
    arguments, and no models directory."""


def command(state, host, port, server_args):
    env = drop_credentials(dict(os.environ), server_args)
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
