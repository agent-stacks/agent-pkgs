# Patches packages of the llm-agents set. Compose it after
# llm-agents.nix's shared-nixpkgs overlay. ADR 0024.
final: prev: {
  llm-agents = prev.llm-agents // {
    # Adds CODEX_FLOX_PLUGIN_ROOT, the env var agent-stacks passes
    # plugins through (agent-stacks ADR 0007, ADR 0024 here), and
    # `codex debug base-instructions`, which prints the instructions
    # agent-stacks puts in the model catalog it hands codex for a model
    # gateway.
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
      # MCP server or skill from CODEX_FLOX_PLUGIN_ROOT, or loads them
      # without one. Plugins are the only way agent-stacks hands codex
      # skills. Forced on, so the check doesn't rest on upstream's
      # recipe running install checks. That also runs upstream's own
      # install checks (its versionCheckHook today) even if upstream
      # turns them off, so one that breaks on a codex bump fails this
      # build until the overlay changes.
      doInstallCheck = true;
      postInstallCheck = (old.postInstallCheck or "") + ''
        plugin_root=$(mktemp -d)
        probe=$plugin_root/flox-check/probe
        mkdir -p $probe/.codex-plugin
        echo '{"name":"probe","version":"1.0.0"}' > $probe/.codex-plugin/plugin.json
        echo '{"mcpServers":{"flox-probe":{"command":"true"}}}' > $probe/.mcp.json
        mkdir -p $probe/skills/probe-skill
        printf -- '---\nname: probe-skill\ndescription: Flox probe.\n---\n' \
          > $probe/skills/probe-skill/SKILL.md
        # The skills in the prompt, one `- <name> (<file>)` a line, for a
        # failure message: the whole prompt is tens of kilobytes. When
        # none match, codex's format has likely changed, so print the
        # start of what it printed instead.
        skill_names() {
          local found
          found=$(grep -o -- '- [^ ]*: [^\\]*(file: [^)]*)' <<<"$1" \
            | sed -E 's/^- ([^ ]*): .*\(file: ([^)]*)\)$/- \1 (\2)/' \
            | head -20) || true
          if [[ -n $found ]]; then
            echo "$found" >&2
          else
            echo "(no skill entries found; codex's output may have changed format. Its first 2000 bytes:)" >&2
            head -c 2000 <<<"$1" >&2
            echo >&2
          fi
        }
        # Each codex run gets 60 seconds, so one that hangs, such as on
        # the network, fails the build instead of stalling it.
        run_codex() {
          local rc=0
          HOME=$(mktemp -d) CODEX_HOME=$(mktemp -d) \
            timeout 60 $out/bin/codex "$@" < /dev/null || rc=$?
          if (( rc != 0 )); then
            echo "codex $* failed, or ran past 60 seconds (exit $rc)" >&2
            return $rc
          fi
        }
        probe_codex() {
          run_codex -c plugins.probe@flox-check.enabled=true "$@"
        }
        with_root=$(CODEX_FLOX_PLUGIN_ROOT=$plugin_root probe_codex mcp list)
        without_root=$(probe_codex mcp list)
        if [[ $with_root != *flox-probe* ]]; then
          echo "codex did not load a plugin from CODEX_FLOX_PLUGIN_ROOT:" >&2
          echo "$with_root" >&2
          exit 1
        fi
        if [[ $without_root == *flox-probe* ]]; then
          echo "codex loaded a plugin with CODEX_FLOX_PLUGIN_ROOT unset" >&2
          exit 1
        fi
        skills_with=$(CODEX_FLOX_PLUGIN_ROOT=$plugin_root probe_codex debug prompt-input)
        skills_without=$(probe_codex debug prompt-input)
        if [[ $skills_with != *probe:probe-skill* ]]; then
          echo "codex did not list probe:probe-skill with CODEX_FLOX_PLUGIN_ROOT set. Skills it listed:" >&2
          skill_names "$skills_with"
          exit 1
        fi
        if [[ $skills_without == *probe:probe-skill* ]]; then
          echo "codex listed probe:probe-skill with CODEX_FLOX_PLUGIN_ROOT unset. Skills it listed:" >&2
          skill_names "$skills_without"
          exit 1
        fi
        instructions=$(run_codex debug base-instructions)
        if [[ $instructions != "You are "* ]]; then
          echo "codex debug base-instructions printed no instructions:" >&2
          echo "$instructions" | head -5 >&2
          exit 1
        fi
      '';
    });
  };
}
