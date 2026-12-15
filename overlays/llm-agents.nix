# Patches packages of the llm-agents set. Compose it after
# llm-agents.nix's shared-nixpkgs overlay. ADR 0024, and ADR 0033 for
# pi.
{ llm-agents, pi-src }:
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

    # pi built from its git tag with agent-stacks' patches, in place of
    # upstream's build from the npm tarball, whose code is a minified
    # bundle no patch can target. ADR 0033.
    #
    # bun is the one llm-agents.nix pins for its own bun-compiled
    # packages: `bun build --compile` copies it into the binary, and
    # that set pins it because some bun releases emit a broken one.
    pi = final.callPackage ./pi/package.nix {
      src = pi-src;
      inherit (llm-agents.inputs.nixpkgs.legacyPackages.${final.stdenv.hostPlatform.system}) bun;
      inherit (prev.llm-agents) formatelf versionCheckHomeHook;
    };

    # Adds AGENT_DECK_HOME: an absolute path there holds all of
    # agent-deck's config, data and cache, and the XDG dirs and
    # ~/.agent-deck are not read. `agent-stacks launch agent-deck` seeds
    # a config there, which upstream agent-deck ignores. The patch is
    # https://github.com/asheshgoplani/agent-deck/pull/3616 whole (its
    # diff from 5d5bce3d to 8943e3df), proposed in
    # https://github.com/asheshgoplani/agent-deck/discussions/2941.
    # Drop the patch once that pull request is merged and released.
    #
    # agent-deck-home-tests.patch makes nine of that pull request's tests
    # skip in the linux sandbox, where / is owned by the overflow uid
    # 65534 and agent-deck refuses every AGENT_DECK_HOME below it. Drop
    # it once the pull request's tests pass there.
    #
    # builtins.path for the same reason as codex's patch above.
    agent-deck = prev.llm-agents.agent-deck.overrideAttrs (old: {
      patches = (old.patches or [ ]) ++ [
        (builtins.path {
          path = ./agent-deck-home.patch;
          name = "agent-deck-home.patch";
        })
        (builtins.path {
          path = ./agent-deck-home-tests.patch;
          name = "agent-deck-home-tests.patch";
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
        # In the linux sandbox / is owned by the overflow uid 65534, so
        # agent-deck refuses every AGENT_DECK_HOME there, naming it. That
        # refusal also shows the binary reads the variable.
        with_home=$(config_file AGENT_DECK_HOME=$deck_home 2>&1) || true
        without_home=$(config_file)
        refused="AGENT_DECK_HOME $deck_home: directory / is owned by uid 65534,"
        if [[ $with_home != *" $deck_home/config.toml" && $with_home != *"$refused"* ]]; then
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

    # Through tmux, terminal-browser re-sends each whole frame under the
    # same image id, so the terminal shows nothing until the new image is
    # in and a tmux split blinks while scrolling. Upstream fix:
    # https://github.com/zenbu-labs/terminal-browser/pull/493 (issue #490).
    # Rebuilds the pixel.node engine from the release's source with that
    # change. Drop this once a release carries #493.
    #
    # Known gap, raised in #493's review: the alternate image id is the
    # first one with its low bit flipped, and the first comes from the
    # process id, so two tmux browsers whose process ids are neighbours
    # can draw over, or delete, each other's frame.
    terminal-browser =
      let
        old = prev.llm-agents.terminal-browser;
        inherit (prev.stdenv) hostPlatform;
        # The source hash is for this version. A terminal-browser bump fails
        # here on purpose: check whether the release has #493, then drop
        # this override or move the hash and patch to the new version.
        src = prev.fetchFromGitHub {
          owner = "zenbu-labs";
          repo = "terminal-browser";
          rev = "v0.19.0";
          hash = "sha256-RBMQCo9hG7rdXdw9byTPr/wPo9E+FQ0Q4U/Ype5IaWE=";
        };
        engine = prev.rustPlatform.buildRustPackage {
          pname = "terminal-browser-pixel-node";
          inherit (old) version;
          inherit src;
          sourceRoot = "${src.name}/pixel/engine";
          patches = [
            (builtins.path {
              path = ./terminal-browser-tmux-double-buffer.patch;
              name = "terminal-browser-tmux-double-buffer.patch";
            })
          ];
          cargoHash = "sha256-V9RUnnE5SBjjrIYR1wDqTE0jcrY+1PCndFuDmMlPRDE=";
          cargoBuildFlags = [
            "-p"
            "pixel-node"
          ];
          doCheck = false;
          installPhase = ''
            runHook preInstall
            install -Dm755 target/*/release/libpixel_node${hostPlatform.extensions.sharedLibrary} $out/lib/pixel.node
            runHook postInstall
          '';
        };
        platform =
          if hostPlatform.isDarwin then
            "darwin-${if hostPlatform.isAarch64 then "arm64" else "x64"}"
          else
            "linux-${if hostPlatform.isAarch64 then "arm64" else "x64"}";
        native = "lib/terminal-browser/browser/node_modules/@zenbu-labs/pixel-native-${platform}/pixel.node";
      in
      assert old.version == "0.19.0";
      old.overrideAttrs (prevAttrs: {
        postInstall = (prevAttrs.postInstall or "") + ''
          test -f $out/${native}
          install -m755 ${engine}/lib/pixel.node $out/${native}
        '';
        # codesignCheckHook wants zenbu-labs' Developer ID on every Mach-O.
        # The rebuilt engine carries only an ad-hoc signature, which Electron
        # loads fine, so drop that hook on darwin. Not versionCheckHook
        # either: launching the app from $out leaves the .app bundle with
        # flags the Nix daemon may not clear ("clearing flags of path ...
        # Operation not permitted"). postInstallCheck below still runs.
        nativeInstallCheckInputs =
          if hostPlatform.isDarwin then [ ] else prevAttrs.nativeInstallCheckInputs or [ ];
        # On Linux the fixup phase patchelfs and strips the shipped copy
        # again, so only its code is compared there.
        postInstallCheck =
          (prevAttrs.postInstallCheck or "")
          + (
            if hostPlatform.isLinux then
              ''
                code() {
                  $OBJCOPY -O binary --only-section=.text "$1" "$2"
                }
                code ${engine}/lib/pixel.node built.text
                code $out/${native} shipped.text
              ''
            else
              ''
                ln -s ${engine}/lib/pixel.node built.text
                ln -s $out/${native} shipped.text
              ''
          )
          + ''
            cmp -s built.text shipped.text || {
              echo "terminal-browser does not ship the rebuilt pixel.node" >&2
              exit 1
            }
          '';
        passthru = (prevAttrs.passthru or { }) // {
          pixel-node = engine;
        };
      });
  };
}
