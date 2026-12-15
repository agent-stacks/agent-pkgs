# Patches packages of the llm-agents set. Compose it after
# llm-agents.nix's shared-nixpkgs overlay. ADR 0024.
final: prev: {
  llm-agents = prev.llm-agents // {
    # Adds the env vars agent-stacks passes skills and plugins through
    # (agent-stacks ADR 0007, ADR 0024 here), and `codex debug
    # base-instructions`, which prints the instructions agent-stacks
    # puts in the model catalog it hands codex for a model gateway.
    #
    # builtins.path gives the patch its own store path. A plain path sits
    # inside this flake's source, so every commit would rebuild codex.
    codex = prev.llm-agents.codex.overrideAttrs (old: {
      patches = (old.patches or [ ]) ++ [
        (builtins.path {
          path = ./codex-flox-fragments.patch;
          name = "codex-flox-fragments.patch";
        })
      ];

      # A patch that still applies and compiles can stop working after a
      # codex bump. Fail the build if codex no longer loads a plugin's
      # MCP server from CODEX_FLOX_PLUGIN_ROOT, or loads it without one.
      postInstallCheck = (old.postInstallCheck or "") + ''
        plugin_root=$(mktemp -d)
        probe=$plugin_root/flox-check/probe
        mkdir -p $probe/.codex-plugin
        echo '{"name":"probe","version":"1.0.0"}' > $probe/.codex-plugin/plugin.json
        echo '{"mcpServers":{"flox-probe":{"command":"true"}}}' > $probe/.mcp.json
        servers() {
          HOME=$(mktemp -d) CODEX_HOME=$(mktemp -d) \
            $out/bin/codex -c plugins.probe@flox-check.enabled=true mcp list < /dev/null
        }
        with_root=$(CODEX_FLOX_PLUGIN_ROOT=$plugin_root servers)
        without_root=$(servers)
        if [[ $with_root != *flox-probe* ]]; then
          echo "codex did not load a plugin from CODEX_FLOX_PLUGIN_ROOT:" >&2
          echo "$with_root" >&2
          exit 1
        fi
        if [[ $without_root == *flox-probe* ]]; then
          echo "codex loaded a plugin with CODEX_FLOX_PLUGIN_ROOT unset" >&2
          exit 1
        fi
        instructions=$(HOME=$(mktemp -d) CODEX_HOME=$(mktemp -d) \
          $out/bin/codex debug base-instructions < /dev/null)
        if [[ $instructions != "You are "* ]]; then
          echo "codex debug base-instructions printed no instructions:" >&2
          echo "$instructions" | head -5 >&2
          exit 1
        fi
      '';
    });

    # Adds AGENT_DECK_HOME: an absolute path there holds all of
    # agent-deck's config, data and cache, and the XDG dirs and
    # ~/.agent-deck are not read. `agent-stacks launch agent-deck` seeds
    # a config there, which upstream agent-deck ignores. The patch is
    # https://github.com/asheshgoplani/agent-deck/pull/3616 whole (its
    # diff from 5d5bce3d to 8943e3df), proposed in
    # https://github.com/asheshgoplani/agent-deck/discussions/2941.
    # Drop the patch once that pull request is merged and released.
    #
    # builtins.path for the same reason as codex's patch above.
    agent-deck = prev.llm-agents.agent-deck.overrideAttrs (old: {
      patches = (old.patches or [ ]) ++ [
        (builtins.path {
          path = ./agent-deck-home.patch;
          name = "agent-deck-home.patch";
        })
      ];

      # Fail the build if agent-deck no longer takes its config from
      # AGENT_DECK_HOME, or no longer takes it from XDG_CONFIG_HOME
      # without the variable. agent-stacks tells a deck that reads
      # AGENT_DECK_HOME by finding the name in the binary, so fail the
      # build if the binary no longer holds it.
      postInstallCheck = (old.postInstallCheck or "") + ''
        if ! grep -q AGENT_DECK_HOME $out/bin/agent-deck; then
          echo "agent-deck's binary does not name AGENT_DECK_HOME" >&2
          exit 1
        fi
        deck_home=$(mktemp -d)
        xdg=$(mktemp -d)
        config_file() {
          env HOME=$(mktemp -d) XDG_CONFIG_HOME=$xdg/config \
            XDG_DATA_HOME=$xdg/data XDG_CACHE_HOME=$xdg/cache \
            XDG_STATE_HOME=$xdg/state "$@" \
            $out/bin/agent-deck --help < /dev/null | grep 'Config file:'
        }
        with_home=$(config_file AGENT_DECK_HOME=$deck_home)
        without_home=$(config_file)
        if [[ $with_home != *" $deck_home/config.toml" ]]; then
          echo "agent-deck did not read its config from AGENT_DECK_HOME:" >&2
          echo "$with_home" >&2
          exit 1
        fi
        if [[ $without_home != *" $xdg/config/agent-deck/config.toml" ]]; then
          echo "agent-deck did not read its config from XDG_CONFIG_HOME:" >&2
          echo "$without_home" >&2
          exit 1
        fi
      '';
    });
  };
}
