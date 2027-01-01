{
  description = "Nix package set for Agent Plugins and Agent Stacks";

  # The cache the agent CLIs re-exported from llm-agents.nix are built
  # into upstream. Whether a path hits depends on it having been built
  # from inputs identical to ours, which the two nixpkgs revisions
  # currently agree on for a good part of the set; where they do not,
  # Nix treats the miss as a miss and builds. Offered rather than
  # imposed: an untrusted user gets a warning and no substituter, which
  # costs build time and nothing else.
  nixConfig = {
    extra-substituters = [ "https://cache.numtide.com" ];
    extra-trusted-public-keys = [
      "niks3.numtide.com-1:DTx8wZduET09hRmMtKdQDxNNthLQETkc/yaX7M4qK0g="
    ];
  };

  inputs = {
    # The Flox nixpkgs fork, not upstream. Publishing to a Flox catalog
    # requires a nixpkgs revision the catalog server has a page for, and
    # those pages track this fork — an upstream revision is rejected
    # with "specifies a page or catalog that does not exist in this
    # instance". Building against the nixpkgs we publish against keeps
    # what we build and what the catalog serves identical.
    nixpkgs.url = "github:flox/nixpkgs/unstable";

    # The agent CLIs themselves — claude-code, codex, opencode and the
    # rest — packaged by numtide and updated daily. Its nixpkgs is
    # deliberately not followed to ours: the set pins its own bun to
    # keep the bun-built packages substitutable, and following would
    # take that pin away.
    llm-agents.url = "github:numtide/llm-agents.nix";

    # pi's own source at a release tag. overlays/llm-agents.nix builds
    # pi from it with the patches agent-stacks needs, in place of
    # llm-agents.nix's build from the npm tarball. The tag is the
    # version, and it moves only by editing it here in a reviewed pull
    # request, never with the hourly update. ADR 0033.
    pi-src = {
      url = "github:earendil-works/pi/v1.10.0";
      flake = false;
    };

    # What pkgs/skillspector and pkgs/omlx are built with: uv2nix
    # turns a uv.lock into a Python package set, pyproject-nix builds
    # that set, and pyproject-build-systems supplies the build
    # backends the sdists in it need. Libraries evaluated, not
    # packages built, so all three follow our nixpkgs as their READMEs
    # recommend, and move with it in the hourly flake.lock update,
    # which builds neither package before landing. ADR 0020.
    pyproject-nix = {
      url = "github:pyproject-nix/pyproject.nix";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    uv2nix = {
      url = "github:pyproject-nix/uv2nix";
      inputs.pyproject-nix.follows = "pyproject-nix";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    pyproject-build-systems = {
      url = "github:pyproject-nix/build-system-pkgs";
      inputs.pyproject-nix.follows = "pyproject-nix";
      inputs.uv2nix.follows = "uv2nix";
      inputs.nixpkgs.follows = "nixpkgs";
    };
  };

  outputs = { self, nixpkgs, llm-agents, pi-src, pyproject-nix, uv2nix, pyproject-build-systems }:
    let
      # Every system this set is built, cached and published for.
      # x86_64-darwin is absent: Intel Macs are not a target.
      systems = [ "x86_64-linux" "aarch64-linux" "aarch64-darwin" ];

      # Whether lib/build-agent-plugin.nix builds pi packages: the
      # builder that does takes piForCheck, and reads a call's `pi`
      # key. A builder written by an older import has neither.
      builderTakesPi =
        (builtins.functionArgs (import ./lib/build-agent-plugin.nix)) ? piForCheck;

      # The predicate is scoped to the one pname rather than the whole
      # instance, so anything drifting into another package still fails
      # loudly. It governs only packages built through this flake; a
      # consumer's own nixpkgs config is untouched.
      #
      # The other unfree licence allowed is the CUDA EULA, and only it:
      # NVIDIA's CUDA libraries, which agent-gateway-llama-cpp-cuda's
      # llama.cpp links. A package under any other unfree licence still
      # fails.
      pkgsFor = system: import nixpkgs {
        inherit system;
        config.allowUnfreePredicate = pkg:
          nixpkgs.lib.getName pkg == "agent-stacks-bin"
          || (let licenses = nixpkgs.lib.toList (pkg.meta.license or [ ]); in
            licenses != [ ] && builtins.all
              (l: builtins.elem l (with nixpkgs.lib.licenses; [ nvidiaCuda nvidiaCudaRedist ]))
              licenses);
      };

      forAllSystems = f: nixpkgs.lib.genAttrs systems (system: f (pkgsFor system));

      # llm-agents.nix built against the nixpkgs above rather than the
      # one it pins. Its own `packages.*` are built against upstream
      # nixpkgs, which the catalog has no page for; the shared-nixpkgs
      # overlay is how that flake supports being rebuilt against a
      # consumer's package set.
      #
      # allowUnfree is on for this instance and this instance only.
      # Roughly a seventh of the set is unfree, upstream adds packages
      # daily, and a name list here would be stale within the week. The
      # narrow predicate above still governs everything under pkgs/.
      llmAgentsPkgsFor = system: import nixpkgs {
        inherit system;
        config.allowUnfree = true;
        overlays = [
          llm-agents.overlays.shared-nixpkgs
          (import ./overlays/llm-agents.nix { inherit llm-agents pi-src; })
        ];
      };

      # Attributes llm-agents.nix exposes that are not packages of this
      # set: the nixpkgs builders and fetchers it patches, its setup
      # hooks, the toolchains it builds its own packages with, and two
      # flake output names. Upstream publishes all of these in its own
      # packages output, so there is no upstream list to defer to —
      # this one is ours, and the re-export-is-packages check fails
      # when upstream grows another.
      #
      # Setup hooks are named here regardless of what platforms they
      # run on. formatelf (auto-formatelf-hook) is Linux-only, so
      # `lib.meta.availableOn` hides it from every check run on
      # aarch64-darwin — it still has to be named explicitly, or it
      # slips back onto packages.x86_64-linux and packages.aarch64-linux
      # unnoticed.
      #
      # bun-bin and go-bin do ship runnable binaries. They are excluded
      # by judgement rather than by rule: they are build inputs for
      # that flake, and nixpkgs already has bun and go.
      #
      # default and formatter are flake output names fixed by the flake
      # schema rather than package names upstream chose, which is why
      # excluding them by name cannot rot the way a package denylist
      # would.
      notPackages = [
        "buildNpmPackage"
        "fetchPnpmDeps"
        "flake-inputs"
        "darwinOpenptyHook"
        "unpinCargoMsrvHook"
        "unpinGoModVersionHook"
        "versionCheckHomeHook"
        "formatelf"
        "codesignCheckHook"
        "bun-bin"
        "go-bin"
        "default"
        "formatter"
        "wrapBuddy"
        "site"
        "cargoDefaultProfileHook"
        "hindsight-client"
      ];

      # Real packages whose packager omitted meta.mainProgram. Empty
      # today. Listing one here keeps it published and silences the
      # re-export-is-packages check for that name alone.
      notPackagesExempt = [ ];

      # Upstream's packages/ also holds builders, setup hooks and the
      # toolchains it builds with. They are derivations, not functions,
      # so no property distinguishes them from packages — they are
      # named in notPackages above and ADR 0015 records why. Broken and
      # foreign-platform packages are dropped the same way that flake
      # drops them from its own packages output: a package that cannot
      # run on aarch64-darwin has no business being an aarch64-darwin
      # job.
      llmAgentsFor = system:
        let
          pkgs = llmAgentsPkgsFor system;
          keep = name: p:
            !(builtins.elem name notPackages)
            && nixpkgs.lib.isDerivation p
            && nixpkgs.lib.meta.availableOn pkgs.stdenv.hostPlatform p
            && !(p.meta.broken or false);

          # Exceptions only; everything else is an agent-tool. Only the
          # meta attribute changes, so no store path changes. Not
          # overrideAttrs, nor lib.addMetaAttrs, which calls it: some
          # llm-agents packages, such as hermes-agent, are wrappers
          # whose overrideAttrs throws.
          categories = import ./mappings/agent-categories.nix;
          withCategory = name: p: p // {
            meta = (p.meta or { }) // {
              category = categories.${name} or "agent-tool";
            };
          };
        in
        nixpkgs.lib.mapAttrs withCategory
          (nixpkgs.lib.filterAttrs keep pkgs.llm-agents);

      # Every subdirectory of pkgs/ with a default.nix is a package.
      # `agent-stacks import --pkgs-dir pkgs` drops packages here; no
      # central list to edit.
      pluginDirs = pkgs:
        let
          entries = builtins.readDir ./pkgs;
          hasPackage = name:
            entries.${name} == "directory"
            && builtins.pathExists (./pkgs + "/${name}/default.nix");
        in
        builtins.filter hasPackage (builtins.attrNames entries);

      mkLib = pkgs: {
        # Every plugin is validated by the agent-stacks CLI from this set.
        # The reference is lazy: pkgs/agent-stacks is not built by
        # buildAgentPlugin, so naming it here does not recurse.
        #
        # lib/build-agent-plugin.nix and pkgs/agent-stacks are written by
        # `agent-stacks import`, which pins the binary that ran it; edit
        # them in agent-stacks-cli (agent-stacks ADR 0012, "Import writes
        # what builds its packages, and records where"). The builder
        # takes the package and builds with its bare binary,
        # passthru.unwrapped: a plugin build assembles and checks, never
        # audits, so it must not depend on SkillSpector.
        #
        # A builder that builds pi packages (agent-stacks ADR 0082, "A
        # plugin carries a pi package in dev.pi/") takes
        # this set's patched pi as piForCheck: a plugin's pi package
        # then fails to build unless `pi resources --json` lists every
        # extension import recorded. A builder written by an older
        # import has no such formal, and callPackage refuses an
        # argument the function does not take, so it is passed only
        # when the builder declares it. The reference is lazy: only a
        # plugin with a `pi` block builds pi.
        buildAgentPlugin =
          let
            builder = ./lib/build-agent-plugin.nix;
          in
          pkgs.callPackage builder ({
            agent-stacks = (mkPackages pkgs).agent-stacks;
          } // nixpkgs.lib.optionalAttrs builderTakesPi {
            piForCheck = (llmAgentsPkgsFor pkgs.stdenv.hostPlatform.system).llm-agents.pi;
          });
        # lib/build-agent-model.nix is written by import beside it, and
        # takes the same package: its bare binary writes each model's
        # model.json and checks it (agent-stacks ADR 0051, "A model
        # package links each file and writes model.json at build").
        # Both need agent-stacks 0.10.0-331 or later, which the pin is.
        # The agent-model-* packages call it.
        buildAgentModel = pkgs.callPackage ./lib/build-agent-model.nix {
          agent-stacks = (mkPackages pkgs).agent-stacks;
        };
        mkAgentStack = pkgs.callPackage ./lib/mk-agent-stack.nix {
          # Every stack runs the agent-stacks CLI from this set. Taken from
          # mkPackages rather than callPackage'd a second time, so the
          # stack runs the same binary as `nix run .#agent-stacks`. The
          # bare binary, not the package wrapped with skillspector on its
          # PATH: a stack launches an agent and never audits, and the
          # launcher passes its environment on, so the wrapper would put
          # skillspector on every agent's PATH and its closure in every
          # stack (ADR 0020). The reference is lazy: pkgs/agent-stacks
          # does not build a stack, so forcing it here does not recurse.
          defaultAgentStacks = (mkPackages pkgs).agent-stacks.unwrapped;
        };
      };

      mkPackages = pkgs:
        let
          lib' = mkLib pkgs;
          # The uv2nix inputs are in scope for pkgs/skillspector and
          # pkgs/omlx, which take them as arguments; nothing else in
          # pkgs/ names them. SkillSpector's own source is pinned in
          # pkgs/skillspector/source.json. llmAgentsPkgsFor is in scope
          # for pkgs/agent-sandbox-nono, which runs llm-agents.nix's
          # nono.
          scope = {
            inherit (lib') buildAgentPlugin buildAgentModel mkAgentStack;
            inherit pyproject-nix uv2nix pyproject-build-systems llmAgentsPkgsFor;
          } // built;
          built = nixpkgs.lib.genAttrs (pluginDirs pkgs) (name:
            pkgs.newScope scope (./pkgs + "/${name}") { });
        in
        built;

      # What the catalog is fed from: the plugins built here, plus every
      # agent CLI re-exported from llm-agents.nix. Kept separate from
      # mkPackages so that forcing one plugin does not force the whole
      # re-exported set — mkLib reaches into mkPackages for agent-stacks
      # on every plugin build.
      mkAllPackages = pkgs:
        let
          # A package of pkgs/ that cannot run on this system is left out
          # of it, as the re-export below drops its foreign-platform
          # packages: omlx needs MLX and Metal, so is aarch64-darwin only.
          built = nixpkgs.lib.filterAttrs
            (_: p: nixpkgs.lib.meta.availableOn pkgs.stdenv.hostPlatform p)
            (mkPackages pkgs);
          llmAgents = llmAgentsFor pkgs.stdenv.hostPlatform.system;
          # This set owns the name: a package written here is what the
          # catalog serves, and the re-export is shadowed. Warned about
          # rather than tolerated silently, because pkgs/ grows by
          # import and upstream grows daily — a collision is how a
          # plugin quietly stops matching what upstream publishes.
          clashes = builtins.attrNames (builtins.intersectAttrs built llmAgents);
        in
        nixpkgs.lib.warnIf (clashes != [ ])
          "agent-pkgs and llm-agents.nix both define ${toString clashes}; the package from pkgs/ wins"
          (llmAgents // built);

      # The gates alone: mkChecks without the packages. `nix flake
      # check` builds everything `checks` names, and a package built
      # there repeats what Hydra does from `packages.*` — on a GitHub
      # runner, for every package, on every push. Evaluation is not
      # given up with it: flake check evaluates every output, packages
      # included, and builds only what `checks` names.
      mkGates = pkgs: removeAttrs (mkChecks pkgs) (builtins.attrNames (mkPackages pkgs));

      mkChecks = pkgs:
        mkPackages pkgs // {
          # bunLockModules lays out a fixture lock as npm's os/cpu/libc
          # rule selects it, for each platform, nested packages going
          # with a skipped parent (ADR 0030). The real locks have no
          # platform packages, so this is the only place the rule runs.
          # Layout only: the fixture's hashes are never fetched.
          bun-lock-modules =
            let
              layoutOn = config: (pkgs.callPackage ./lib/bun-lock-modules.nix { } {
                name = "fixture";
                src = ./tests/bun-lock-modules;
                host = nixpkgs.lib.systems.elaborate config;
              }).layout;
              common = [ "node_modules/@s/scoped" "node_modules/not-win" "node_modules/plain" "node_modules/plain/node_modules/nested" ];
              expect = {
                "aarch64-apple-darwin" = [ "node_modules/darwin-arm64" ] ++ common;
                "x86_64-unknown-linux-gnu" = [ "node_modules/linux-x64-gnu" "node_modules/linux-x64-gnu/node_modules/child" ] ++ common;
                "x86_64-unknown-linux-musl" = [ "node_modules/linux-x64-musl" ] ++ common;
                "aarch64-unknown-linux-gnu" = common;
              };
              wrong = nixpkgs.lib.filterAttrs (config: want:
                nixpkgs.lib.sort (a: b: a < b) (layoutOn config) != nixpkgs.lib.sort (a: b: a < b) want) expect;
            in
            pkgs.runCommand "bun-lock-modules" { } (
              if wrong == { } then "touch $out"
              else ''
                echo ${nixpkgs.lib.escapeShellArg (builtins.toJSON (nixpkgs.lib.mapAttrs (c: _: layoutOn c) wrong))} >&2
                exit 1
              ''
            );

          # The list handed to assemble-plugin: a declared dependency
          # ahead of the defaults, a token's own package when nothing
          # was declared, its main program when the binary is not its
          # name, no repeat of a package already listed under its own
          # binary, and nothing at all, declared or not, for a record
          # naming no runtime.
          runtime-candidates =
            let
              lib' = mkLib pkgs;
              src = pkgs.runCommand "runtime-candidates-src" { } ''
                mkdir -p $out/skills/one/scripts
                printf -- '---\nname: one\ndescription: Does things.\n---\nBody.\n' \
                  > $out/skills/one/SKILL.md
                printf '#!/usr/bin/env python3\nprint(1)\n' > $out/skills/one/scripts/a.py
                printf '#!/usr/bin/env ruby\nputs 1\n' > $out/skills/one/scripts/b.rb
                printf '#!/usr/bin/env nodejs\n1\n' > $out/skills/one/scripts/c.js
                chmod +x $out/skills/one/scripts/*
              '';
              mk = args: lib'.buildAgentPlugin ({
                name = "runtime-candidates";
                inherit src;
                sourceUrl = "https://example.test/runtime-candidates";
                manifest = {
                  "$schema" = "https://agent-plugins.org/schemas/1.1.0/plugin.schema.json";
                  name = "runtime-candidates";
                };
                skills.one = "skills/one";
                requiredRuntimes = [ "nodejs" "python3" "ruby" ];
                # What import records; a hand-written call gets no
                # defaults unless it names them (agent-stacks ADR 0012,
                # "Import writes what builds its packages, and records
                # where").
                defaultDependencies = [ "bash" "python3" "nodejs" ];
              } // args);
              pinned = mk { dependencies = [ "python312" ]; };
              named = mk { };
              empty = mk { requiredRuntimes = [ ]; };
              idle = mk { requiredRuntimes = [ ]; dependencies = [ "python312" ]; };
              shells = mk { requiredRuntimes = [ "bash" "ruby" ]; };
              unknown = builtins.tryEval
                (builtins.deepSeq (attrs (mk { dependencies = [ "no-such-package" ]; })) true);
              attrs = p: map (c: "${c.tier}:${c.attr}") p.passthru.agentPlugin.runtimeCandidates;
              expect = what: got: want:
                if got == want then "" else throw
                  ("runtime-candidates: ${what}: handed over ${builtins.toJSON got}, want ${builtins.toJSON want}");
              linksInto = plugin: tok: pkg: ''
                target="$(readlink ${plugin}/share/agent-plugins/runtime-candidates/bin/${tok})"
                case "$target" in
                  ${pkg}/*) ;;
                  *) echo "${tok} -> $target, want ${pkg}" >&2; exit 1 ;;
                esac
              '';
            in
            pkgs.runCommand "runtime-candidates" { } ''
              ${expect "pinned" (attrs pinned)
                [ "declared:python312" "default:bash" "default:python3" "default:nodejs"
                  "named:nodejs" "named:python3" "named:ruby" ]}
              ${expect "empty" (attrs empty) [ ]}
              ${expect "idle" (attrs idle) [ ]}
              ${expect "shells" (attrs shells)
                [ "default:bash" "default:python3" "default:nodejs" "named:ruby" ]}
              ${expect "unknown dependency fails" unknown.success false}
              ${linksInto pinned "python3" pkgs.python312}
              ${linksInto named "python3" pkgs.python3}
              ${linksInto named "ruby" pkgs.ruby}
              ${linksInto named "nodejs" pkgs.nodejs}
              touch $out
            '';

          # A source.json records a licence the manifest spells
          # unusually as a string, an SPDX identifier or a
          # lib.licenses attribute name, and the builder treats one
          # this nixpkgs has no licence for as no licence. That is
          # right for a consumer's nixpkgs and wrong here: in this
          # set a string that does not resolve is a mistyped row in
          # the importer's table, an identifier nixpkgs has no
          # licence for, or an attribute a flake.lock update renamed,
          # and the package would ship with no licence and no
          # complaint. Which names exist is a fact about the
          # nixpkgs this flake pins, so the check is this
          # repository's. ADR 0017.
          license-names-resolve =
            let
              built = mkPackages pkgs;
              unresolved = nixpkgs.lib.filterAttrs (_: name: name != null)
                (builtins.mapAttrs (_: p: p.passthru.agentPlugin.unresolvedLicense or null) built);
            in
            if unresolved != { } then
              throw ("these packages record a meta.license that names no lib.licenses licence: "
                + builtins.concatStringsSep ", "
                (nixpkgs.lib.mapAttrsToList (pkg: name: "${pkg} -> ${name}") unresolved))
            else
              pkgs.runCommand "license-names-resolve" { } ''
                touch $out
              '';

          # agent-sandbox-srt (AI-1015) writes srt's whole settings file on
          # each launch: Claude's hosts and every MCP host the staged
          # plugins name, ~/.ssh denied, Claude's state writable, and the
          # caller's options added on top. The dry run prints the file
          # instead of running srt, so the settings are checked here on
          # every system; the sandbox itself is checked by hand (macOS)
          # until a runner can host it.
          agent-sandbox-srt-contract =
            let
              srt = "${(mkPackages pkgs).agent-sandbox-srt}/bin/agent-sandbox-srt";
              patchedSrt = (mkPackages pkgs).agent-sandbox-srt.srt;
            in
            pkgs.runCommand "agent-sandbox-srt-contract" { nativeBuildInputs = [ pkgs.jq ]; } ''
              set -u
              export HOME=$PWD/home TMPDIR=$PWD/tmp AGENT_SANDBOX_SRT_DRY_RUN=1
              # Its own, or a macOS build would make /tmp/claude for the build user.
              export CLAUDE_CODE_TMPDIR=$PWD/agent-tmp
              mkdir -p $HOME $TMPDIR plugins/remote plugins/local
              printf '{"mcpServers":{"seo":{"type":"http","url":"https://app.openseo.so/mcp"}}}' > plugins/remote/.mcp.json
              printf '{"mcpServers":{"cli":{"type":"stdio","command":"x"}}}' > plugins/local/.mcp.json
              export CLAUDE_CODE_PLUGIN_DIRS=$PWD/plugins/remote:$PWD/plugins/local:$PWD/plugins/missing

              ${srt} -- claude --version > s.json 2>cmd
              jq -e '.network.allowedDomains | index("api.anthropic.com") and index("platform.claude.com") and index("app.openseo.so")' s.json
              jq -e '.network.allowedDomains | length == 3' s.json
              jq -e '.filesystem.denyRead | index("~/.ssh")' s.json
              jq -e '.filesystem.allowWrite | index("~/.claude") and index("~/.claude.json")' s.json
              jq -e '.network.deniedDomains == [] and .filesystem.denyWrite == []' s.json
              # On Linux srt runs the bwrap the refusal message names, the
              # one already first on srt's PATH.
              if [ "$(uname -s)" = Linux ]; then
                jq -e '.bwrapPath | endswith("/bin/bwrap")' s.json
                grep -qF "$(dirname "$(jq -r .bwrapPath s.json)")" ${pkgs.sandbox-runtime}/bin/srt ||
                  { echo "bwrapPath is not srt's bwrap"; exit 1; }
              fi
              if [ "$(uname -s)" = Darwin ]; then jq -e 'has("bwrapPath") | not' s.json; fi
              # srt does not follow macOS's /tmp -> /private/tmp link.
              if [ "$(uname -s)" = Darwin ]; then jq -e '.filesystem.allowWrite | index("/private/tmp")' s.json; fi
              # macOS: pbcopy needs the pasteboard service, or copying out
              # of the agent copies nothing. srt reads the key on macOS only.
              if [ "$(uname -s)" = Darwin ]; then
                jq -e '.network.allowMachLookup == ["com.apple.pasteboard.1"]' s.json
              else
                jq -e '.network | has("allowMachLookup") | not' s.json
              fi
              # macOS: Claude saves its login in the login keychain. That
              # needs the file writable and the srt that runs to allow the
              # sysctl a keychain change reads. Linux keeps it in ~/.claude.
              if [ "$(uname -s)" = Darwin ]; then
                jq -e '.filesystem.allowWrite | index("~/Library/Keychains/login.keychain-db*")' s.json
                jq -e '[.filesystem.allowWrite[] | select(contains("Keychains"))] | length == 1' s.json
                runs=$(sed -n 's/^would run: \([^ ]*\) .*/\1/p' cmd)
                [ "$runs" = ${patchedSrt}/bin/srt ] ||
                  { echo "it runs $runs, not the patched srt ${patchedSrt}"; cat cmd; exit 1; }
                grep -qF '(sysctl-name "security.mac.sandbox.sentinel")' \
                  ${patchedSrt}/lib/node_modules/@anthropic-ai/sandbox-runtime/dist/sandbox/macos-sandbox-utils.js ||
                  { echo "the patched srt does not allow the keychain's sysctl"; exit 1; }
              else
                jq -e 'all(.filesystem.allowWrite[]; contains("Keychains") | not)' s.json
              fi
              # srt points TMPDIR here but does not create it on macOS.
              ${srt} -- true >/dev/null 2>&1
              [ -d agent-tmp ] || { echo "agent TMPDIR not created"; exit 1; }
              # "." is writable, so starting at / or ~ would open the whole disk or home.
              for top in / "$HOME"; do
                if (cd "$top" && ${srt} -- true) >/dev/null 2>err; then echo "started from $top"; exit 1; fi
                grep -q 'project folder' err || { echo "no reason for $top"; cat err; exit 1; }
              done
              grep -q -- '--settings .* -- claude --version' cmd

              ${srt} --options '{"allowedDomains":["example.com"],"allowWrite":["/data"],"denyRead":["~/.aws"]}' -- true > o.json 2>/dev/null
              jq -e '.network.allowedDomains | index("example.com") and index("api.anthropic.com")' o.json
              jq -e '(.filesystem.allowWrite | index("/data")) and (.filesystem.denyRead | index("~/.aws"))' o.json

              # macOS: gh checks a certificate itself when SSL_CERT_FILE is
              # set, so the wrapper sets it: to Nix's file if that can be
              # read, to its own if not. Never over the caller's choice.
              # A build sets both variables to a file that does not exist.
              unset SSL_CERT_FILE SSL_CERT_DIR NIX_SSL_CERT_FILE
              certs() { "$@" >/dev/null 2>notes; sed -n 's/^would set: SSL_CERT_FILE=//p' notes; }
              own=$(certs ${srt} -- true)
              if [ "$(uname -s)" = Darwin ]; then
                touch nix.crt
                [ -s "$own" ] || { echo "no certificate file of its own: $own"; exit 1; }
                [ "$(certs env NIX_SSL_CERT_FILE=$PWD/nix.crt ${srt} -- true)" = "$PWD/nix.crt" ] ||
                  { echo "did not use Nix's certificate file"; exit 1; }
                [ "$(certs env NIX_SSL_CERT_FILE=/no-cert-file.crt ${srt} -- true)" = "$own" ] ||
                  { echo "used a certificate file that cannot be read"; exit 1; }
                for mine in SSL_CERT_FILE=$PWD/nix.crt SSL_CERT_DIR=$PWD; do
                  [ -z "$(certs env "$mine" ${srt} -- true)" ] || { echo "set SSL_CERT_FILE over $mine"; exit 1; }
                done
                # With the switch on the trust service answers, and it
                # knows the authorities only the keychain holds.
                [ -z "$(certs ${srt} --options '{"enableWeakerNetworkIsolation":true}' -- true)" ] ||
                  { echo "set SSL_CERT_FILE with the switch on"; exit 1; }
              else
                [ -z "$own" ] || { echo "set SSL_CERT_FILE off macOS"; exit 1; }
              fi

              # A switch is off unless true, and one that is on is named on
              # stderr: flox cannot verify a certificate on macOS without this one.
              jq -es 'all(.[]; has("enableWeakerNetworkIsolation") | not)' s.json o.json
              if grep -q 'enableWeakerNetworkIsolation' cmd; then echo "named a switch that is off"; exit 1; fi
              ${srt} --options '{"enableWeakerNetworkIsolation":false}' -- true > f.json 2>notes
              jq -e 'has("enableWeakerNetworkIsolation") | not' f.json
              if grep -q 'enableWeakerNetworkIsolation' notes; then echo "named a switch that is off"; exit 1; fi
              ${srt} --options '{"enableWeakerNetworkIsolation":true}' -- true > w.json 2>notes
              jq -e '.enableWeakerNetworkIsolation == true' w.json
              grep -q 'enableWeakerNetworkIsolation is on' notes

              # Local ports: a dev server or a test's own server cannot listen
              # without this switch on macOS. Linux has its own loopback.
              jq -es 'all(.[]; .network | has("allowLocalBinding") | not)' s.json o.json f.json
              ${srt} --options '{"allowLocalBinding":true}' -- true > b.json 2>notes
              jq -e '.network.allowLocalBinding == true' b.json
              if [ "$(uname -s)" = Darwin ]; then grep -q 'allowLocalBinding is on' notes; fi
              if [ "$(uname -s)" = Linux ] && grep -q 'allowLocalBinding' notes; then echo "named a switch Linux ignores"; exit 1; fi

              # A socket reaches something outside the sandbox, so the paths
              # are named, and the Nix daemon by name: it can reach any host.
              # srt reads the paths on macOS only, and Linux is told so.
              jq -es 'all(.[]; .network | has("allowUnixSockets") | not)' s.json o.json
              if grep -q -i 'socket' cmd; then echo "named sockets when none are allowed"; exit 1; fi
              ${srt} --options '{"allowUnixSockets":["/var/run/docker.sock"]}' -- true > u.json 2>notes
              jq -e '.network.allowUnixSockets == ["/var/run/docker.sock"]' u.json
              if grep -q 'Nix daemon' notes; then echo "named the Nix daemon without its socket"; exit 1; fi
              if [ "$(uname -s)" = Darwin ]; then grep -q 'Unix sockets allowed: /var/run/docker.sock' notes; fi
              if [ "$(uname -s)" = Linux ]; then grep -q 'no effect on Linux' notes; fi
              for nix in /nix/var/nix/daemon-socket/socket /nix/var/nix/daemon-socket; do
                ${srt} --options "{\"allowUnixSockets\":[\"$nix\"]}" -- true > n.json 2>notes
                jq -e --arg p "$nix" '.network.allowUnixSockets == [$p]' n.json
                if [ "$(uname -s)" = Darwin ]; then grep -q 'the Nix daemon is reachable' notes; fi
                if [ "$(uname -s)" = Linux ] && grep -q 'Nix daemon' notes; then echo "said the Nix daemon is reachable on Linux"; exit 1; fi
              done

              # agent-stacks ADR 0061: launch names the model gateway. A
              # remote one's host is allowed on its port only; srt
              # cannot open one loopback port, so on macOS a gateway
              # there turns allowLocalBinding on, unless the options keep
              # it off, and Linux is told the agent cannot reach it. Each
              # case is said on stderr.
              ${srt} --options '{"modelGateway":{"host":"models.example.com","loopback":false,"port":8443}}' -- true > g.json 2>notes
              jq -e '.network.allowedDomains | index("models.example.com:8443")' g.json
              jq -e '.network.allowedDomains | index("models.example.com") | not' g.json
              jq -e '.network | has("allowLocalBinding") | not' g.json
              ${srt} --options '{"modelGateway":{"host":"2001:db8::1","loopback":false,"port":80}}' -- true > g6.json 2>/dev/null
              jq -e '.network.allowedDomains | index("[2001:db8::1]:80")' g6.json
              # A host that is this machine, said to be remote, stays
              # held to its port by srt's proxy; loopback stays closed.
              ${srt} --options '{"modelGateway":{"host":"0.0.0.0","loopback":false,"port":8000}}' -- true > g0.json 2>/dev/null
              jq -e '.network.allowedDomains | index("0.0.0.0:8000") and (index("0.0.0.0") | not)' g0.json
              jq -e '.network | has("allowLocalBinding") | not' g0.json
              ${srt} --options '{"modelGateway":{"host":"::","loopback":false,"port":8000}}' -- true > g0.json 2>/dev/null
              jq -e '.network.allowedDomains | index("[::]:8000")' g0.json
              ${srt} --options '{"modelGateway":{"host":"127.0.0.1","loopback":true,"port":18080}}' -- true > l.json 2>notes
              jq -e '.network.allowedDomains | index("127.0.0.1") | not' l.json
              if [ "$(uname -s)" = Darwin ]; then
                jq -e '.network.allowLocalBinding == true' l.json
                grep -q 'cannot open one loopback port, so allowLocalBinding is on for the model gateway at 127.0.0.1:18080' notes
                ${srt} --options '{"allowLocalBinding":false,"modelGateway":{"host":"127.0.0.1","loopback":true,"port":18080}}' -- true > lf.json 2>notes
                jq -e '.network | has("allowLocalBinding") | not' lf.json
                grep -q 'the agent cannot reach it' notes
              else
                grep -q "on this machine's loopback, which srt's sandbox cannot reach on Linux" notes
              fi

              for bad in '[1]' '{"allowedDomains":"x"}' '{"allowedDomains":[1]}' '{"allowedDomains":true}' \
                '{"enableWeakerNetworkIsolation":"yes"}' '{"enableWeakerNetworkIsolation":[true]}' '{"other":[]}' '{nope' \
                '{"allowUnixSockets":"/var/run/docker.sock"}' '{"allowLocalBinding":"yes"}' \
                '{"modelGateway":"127.0.0.1:1"}' '{"modelGateway":{"host":"h","port":0,"loopback":true}}' \
                '{"modelGateway":{"host":"h","port":1}}'; do
                if ${srt} --options "$bad" -- true >/dev/null 2>err; then echo "accepted $bad"; exit 1; fi
                [ -s err ] || { echo "no reason for $bad"; exit 1; }
              done
              if ${srt} echo no-separator 2>/dev/null; then exit 1; fi
              touch $out
            '';

          # The Sentry check-in the update workflows run, against a
          # stub curl: what it sends, and the cases where it must send
          # nothing. The script lives beside its action rather than in
          # lib/ because only workflows call it.
          sentry-checkin = pkgs.runCommand "sentry-checkin"
            { nativeBuildInputs = [ pkgs.bash pkgs.coreutils pkgs.jq pkgs.gnugrep pkgs.gnused ]; }
            ''
              bash ${./.github/actions/sentry-checkin/test.sh} \
                ${./.github/actions/sentry-checkin/checkin.sh}
              touch $out
            '';

          # The script audit-plugins.yml records each plugin's audit
          # with, against a stub agent-stacks: what it writes, that a
          # run differing only in its timestamp writes nothing, and
          # that a runner fault is never recorded as the plugin's.
          record-plugin-audit = pkgs.runCommand "record-plugin-audit"
            { nativeBuildInputs = [ pkgs.bash pkgs.coreutils pkgs.diffutils pkgs.jq pkgs.gnugrep pkgs.gnused ]; }
            ''
              bash ${./scripts/record-plugin-audit.test.sh} \
                ${./scripts/record-plugin-audit.sh}
              touch $out
            '';

          # The script that writes .flox/pkgs, against a scratch
          # directory: what it writes, that a name dropped from the
          # input is removed, and that a run repeats exactly.
          gen-flox-pkgs = pkgs.runCommand "gen-flox-pkgs"
            { nativeBuildInputs = [ pkgs.bash pkgs.coreutils pkgs.diffutils pkgs.findutils ]; }
            ''
              bash ${./scripts/gen-flox-pkgs.test.sh} \
                ${./scripts/gen-flox-pkgs.sh}
              touch $out
            '';

          # The committed .flox/pkgs shims are what the generator writes
          # for every package any system builds. A package added or
          # dropped without rerunning scripts/gen-flox-pkgs.sh fails
          # here. A missing .flox/pkgs counts as empty, so that failure
          # is a diff, not an evaluation error.
          flox-pkgs-in-sync =
            let
              names = nixpkgs.lib.unique (nixpkgs.lib.concatMap
                (s: builtins.attrNames (mkAllPackages (pkgsFor s)))
                systems);
              committed =
                if builtins.pathExists ./.flox/pkgs then ./.flox/pkgs else pkgs.emptyDirectory;
            in
            pkgs.runCommand "flox-pkgs-in-sync"
              { nativeBuildInputs = [ pkgs.bash pkgs.coreutils pkgs.diffutils ]; }
              ''
                bash ${./scripts/gen-flox-pkgs.sh} write "$TMPDIR/pkgs" \
                  < ${pkgs.writeText "flox-pkgs-names" (builtins.concatStringsSep "\n" names + "\n")}
                diff -r ${committed} "$TMPDIR/pkgs" || {
                  echo "run scripts/gen-flox-pkgs.sh and commit .flox/pkgs" >&2
                  exit 1
                }
                touch $out
              '';

          # The script update-pkgs.yml moves pkgs/omlx with, against a
          # stub curl and a stub uv: that it skips release candidates
          # upstream does not flag, and changes nothing when the pin is
          # already the newest release.
          omlx-update = pkgs.runCommand "omlx-update"
            { nativeBuildInputs = [ pkgs.bash pkgs.coreutils pkgs.diffutils pkgs.gnugrep pkgs.gnused pkgs.python3 ]; }
            ''
              bash ${./pkgs/omlx/update.test.sh} ${./pkgs/omlx/update.sh}
              touch $out
            '';

          # The script update-pkgs.yml moves pkgs/skillspector with,
          # against a stub curl and a stub nix: the tag it picks, that
          # it writes only the tag, revision and hash in source.json, and
          # that it changes nothing when current or asked to re-lock.
          skillspector-update = pkgs.runCommand "skillspector-update"
            { nativeBuildInputs = [ pkgs.bash pkgs.coreutils pkgs.diffutils pkgs.gnugrep pkgs.gnused pkgs.python3 ]; }
            ''
              bash ${./pkgs/skillspector/update.test.sh} ${./pkgs/skillspector/update.sh}
              touch $out
            '';

          # The page audit-plugins.yml publishes, built from a small
          # pkgs tree: which packages it lists, what it keeps of each
          # finding to link it upstream, and that no finding's text can
          # close the page's script.
          audit-dashboard = pkgs.runCommand "audit-dashboard"
            { nativeBuildInputs = [ pkgs.bash pkgs.coreutils pkgs.gnugrep pkgs.gnused pkgs.jq pkgs.python3 ]; }
            ''
              bash ${./scripts/audit-dashboard.test.sh} \
                ${./scripts/audit-dashboard.py} ${./scripts/audit-dashboard.html}
              touch $out
            '';

          # lib/drop-launch-args.sh, which the k8s and apple sandboxes
          # inline, called directly; their contract checks cover the rest.
          drop-launch-args =
            pkgs.runCommand "drop-launch-args"
              { nativeBuildInputs = [ pkgs.bash pkgs.coreutils pkgs.gnugrep ]; }
              ''
                bash ${./lib/drop-launch-args.test.sh} ${./lib/drop-launch-args.sh}
                touch $out
              '';

          # agent-sandbox-k8s runs the agent in an agent-sandbox Sandbox on
          # Kubernetes. Its options, the manifests its dry run prints, and
          # the live run against a stub kubectl are checked here; a real
          # cluster is checked by hand with flox-kind-demo.
          agent-sandbox-k8s-contract =
            let k8s = "${(mkPackages pkgs).agent-sandbox-k8s}/bin/agent-sandbox-k8s"; in
            pkgs.runCommand "agent-sandbox-k8s-contract"
              { nativeBuildInputs = [ pkgs.bash pkgs.coreutils pkgs.gnugrep pkgs.gnutar pkgs.jq ]; }
              ''
                bash ${./pkgs/agent-sandbox-k8s/contract-test.sh} ${k8s}
                touch $out
              '';

          agent-sandbox-apple-contract =
            let apple = "${(mkPackages pkgs).agent-sandbox-apple}/bin/agent-sandbox-apple"; in
            pkgs.runCommand "agent-sandbox-apple-contract"
              { nativeBuildInputs = [ pkgs.bash pkgs.coreutils pkgs.gnugrep pkgs.jq pkgs.git ]; }
              ''
                bash ${./pkgs/agent-sandbox-apple/contract-test.sh} ${apple}
                touch $out
              '';

          # A plugin built the way a generated source.json calls the
          # builder: src as a pin rather than a derivation, an import
          # record that only reaches passthru, and skills as plain
          # paths. The formals carry no `...`, so this also proves
          # every key a generated file writes is declared.
          source-shape =
            let lib' = mkLib pkgs; in
            lib'.buildAgentPlugin {
              name = "caveman";
              version = "0-unstable-2026-09-07";
              src = {
                owner = "juliusbrussee";
                repo = "caveman";
                rev = "15581d14007fd01fb3f132016741962f34936ca2";
                hash = "sha256-GuCK3oy0DsMOQq7gHjIY/aeaukJcTvelfg+tp7R7Du4=";
              };
              sourceUrl = "https://github.com/juliusbrussee/caveman";
              manifest = {
                "$schema" = "https://agent-plugins.org/schemas/1.1.0/plugin.schema.json";
                name = "caveman";
                description = "Ultra-compressed communication mode";
              };
              skills = { cavecrew = "skills/cavecrew"; };
              # The skill is Markdown only, so import records no
              # interpreters and the package pulls none into its
              # closure. Present because a generated source.json
              # always writes the key.
              requiredRuntimes = [ ];
              # Written into every generated source.json too: the
              # builder holds no list of its own (agent-stacks ADR 0012,
              # "Import writes what builds its packages, and records
              # where").
              defaultDependencies = [ "bash" "python3" "nodejs" ];
              meta = {
                description = "Ultra-compressed communication mode";
                homepage = "https://github.com/juliusbrussee/caveman";
              };
              import = {
                input = "juliusbrussee/caveman";
                flags = [ ];
                warnings = [
                  { path = "skills/cavecrew/SKILL.md"; message = "example, not a real deviation"; }
                ];
              };
            };

          # Every convention ADR 0014 records, asserted on real builds:
          # a declared SPDX licence resolves to the lib.licenses value,
          # an unrecognised licence string yields no assertion at all,
          # a licence the call names is that lib.licenses value and a
          # name nixpkgs lacks is no assertion either,
          # maintainers stay empty, and platforms and category are
          # always present.
          meta-conventions =
            let
              lib' = mkLib pkgs;
              src = pkgs.runCommand "meta-src" { } ''
                mkdir -p $out/skills/one
                printf -- '---\nname: one\ndescription: Does things.\n---\nBody.\n' \
                  > $out/skills/one/SKILL.md
              '';
              mk = { name, license ? null, description ? "Short summary", meta ? { } }:
                lib'.buildAgentPlugin {
                  inherit name src meta;
                  sourceUrl = "https://example.test/${name}";
                  manifest = {
                    "$schema" = "https://agent-plugins.org/schemas/1.1.0/plugin.schema.json";
                    inherit name description;
                  } // nixpkgs.lib.optionalAttrs (license != null) { inherit license; };
                  skills.one = "skills/one";
                  requiredRuntimes = [ ];
                };
              mit = mk { name = "mit-plugin"; license = "MIT"; };
              apache = mk { name = "apache-plugin"; license = "Apache-2.0"; };
              unknown = mk { name = "unknown-plugin"; license = "SEE LICENSE IN LICENSE"; };
              # What `agent-stacks import` writes for a manifest saying
              # "Apache 2.0", "mit" or "Public Domain": the manifest
              # as upstream spelled it, and in meta the SPDX
              # identifier, or the lib.licenses name where SPDX has
              # no identifier.
              named = mk { name = "named-plugin"; license = "Apache 2.0"; meta.license = "Apache-2.0"; };
              recased = mk { name = "recased-plugin"; license = "mit"; meta.license = "MIT"; };
              namedNoSpdx = mk { name = "named-pd-plugin"; license = "Public Domain"; meta.license = "publicDomain"; };
              # The lookup is exact. Import is what knows "mit" is MIT.
              wrongCase = mk { name = "wrong-case-plugin"; license = "mit"; };
              # A name that is not a licence is dropped, and the
              # manifest's own licence then stands.
              badName = mk { name = "bad-name-plugin"; license = "MIT"; meta.license = "no-such-licence"; };
              operatorName = mk { name = "operator-plugin"; meta.license = "AND"; };
              # A caller handing over the licence itself is untouched.
              given = mk { name = "given-plugin"; license = "MIT"; meta.license = nixpkgs.lib.licenses.isc; };
              none = mk { name = "none-plugin"; };
              longDesc = mk {
                name = "long-plugin";
                description = "First sentence. Second sentence carries the rest.";
                meta.description = "First sentence";
              };
              yes = p: f: nixpkgs.lib.boolToString (f p.meta);
              stack = lib'.mkAgentStack {
                name = "conventions-stack";
                harness = "claude";
                plugins = [ mit ];
              };
            in
            pkgs.runCommand "meta-conventions" { } ''
              [ "${mit.meta.license.spdxId}" = MIT ]
              [ "${apache.meta.license.spdxId}" = Apache-2.0 ]
              [ "${yes unknown (m: m ? license)}" = false ]
              [ "${named.meta.license.spdxId}" = Apache-2.0 ]
              [ "${yes named (_: named.passthru.agentPlugin.unresolvedLicense == null)}" = true ]
              [ "${recased.meta.license.spdxId}" = MIT ]
              [ "${yes wrongCase (m: m ? license)}" = false ]
              [ "${yes namedNoSpdx (m: m.license == nixpkgs.lib.licenses.publicDomain)}" = true ]
              [ "${badName.meta.license.spdxId}" = MIT ]
              [ "${badName.passthru.agentPlugin.unresolvedLicense}" = no-such-licence ]
              [ "${yes operatorName (m: m ? license)}" = false ]
              [ "${operatorName.passthru.agentPlugin.unresolvedLicense}" = AND ]
              [ "${given.meta.license.spdxId}" = ISC ]
              [ "${yes none (m: m ? license)}" = false ]
              [ "${yes mit (m: m.maintainers == [ ])}" = true ]
              [ "${yes none (m: m.maintainers == [ ])}" = true ]
              [ "${mit.meta.category}" = agent-plugin ]
              [ "${yes mit (m: m.platforms == nixpkgs.lib.platforms.all)}" = true ]
              [ "${mit.meta.homepage}" = https://example.test/mit-plugin ]
              [ "${none.meta.description}" = "Short summary" ]
              [ "${yes none (m: m ? longDescription)}" = false ]
              [ "${longDesc.meta.description}" = "First sentence" ]
              [ "${longDesc.meta.longDescription}" = \
                "First sentence. Second sentence carries the rest." ]
              [ "${stack.meta.category}" = agent-stack ]
              [ "${yes stack (m: m.platforms == nixpkgs.lib.platforms.all)}" = true ]
              [ "${yes stack (m: m.maintainers == [ ])}" = true ]
              [ "${(mkAllPackages pkgs).claude-code.meta.category}" = agent ]
              [ "${(mkAllPackages pkgs).ccusage.meta.category}" = agent-tool ]
              [ "${(mkAllPackages pkgs).agent-stacks.meta.category}" = agent-tool ]
              touch $out
            '';

          # A stack has no audit output or option any more. A call still
          # passing `audit` must fail evaluation with the reason, not
          # build a stack that silently ignores it, and one without it
          # must still build with the launcher as its only output.
          stack-audit-removed =
            let
              lib' = mkLib pkgs;
              call = extra: lib'.mkAgentStack ({
                name = "no-audit-stack";
                harness = "claude";
              } // extra);
              stack = call { };
              refused = builtins.tryEval (call { audit = { }; }).drvPath;
            in
            assert !refused.success;
            assert stack.outputs == [ "out" ];
            pkgs.runCommand "stack-audit-removed" { } ''
              [ -x ${stack}/bin/no-audit-stack ]
              touch $out
            '';

          # A stack's agent is any name `agent-stacks launch` takes, and
          # no other: its agents and its desktop apps
          # (`supported_names` in agent-stacks'
          # crates/agent-stacks/src/launch/agent.rs). The launcher hands
          # the name to launch as it was given.
          stack-agents =
            let
              lib' = mkLib pkgs;
              call = harness: lib'.mkAgentStack {
                name = "agent-stack";
                inherit harness;
              };
              agents = [
                "agent-deck"
                "claude"
                "codex"
                "opencode"
                "opencode2"
                "pi"
                "codex-desktop"
                "claude-code-desktop"
              ];
              refused = h: !(builtins.tryEval (call h).drvPath).success;
            in
            assert refused "claude-code";
            assert refused "opencode3";
            assert refused "/nix/store/x/bin/claude-desktop";
            pkgs.runCommand "stack-agents" { } (nixpkgs.lib.concatMapStrings (agent: ''
              grep -q ' launch ${agent} -- "\$@"$' ${call agent}/bin/agent-stack
            '') agents + ''
              touch $out
            '');

          # A built stack's launcher tells launch to read no project
          # stack.json: it sets AGENT_STACKS_STACK_FILE=none when the
          # variable is unset or empty, and keeps any other value
          # (agent-stacks ADR 0075; spec Proposal 0007, rule 2.3). The
          # second stack has the launcher's other exports too.
          stack-skips-stack-file =
            let
              lib' = mkLib pkgs;
              call = extra: lib'.mkAgentStack ({
                name = "skip-stack";
                harness = "claude";
              } // extra);
              # A gateway that is never started: the launcher only exports it.
              gateway = (pkgs.writeShellScriptBin "agent-gateway-fake" "").overrideAttrs (old: {
                passthru = (old.passthru or { }) // {
                  agentGateway = { formats = [ "gguf" ]; platforms = systems; };
                };
              });
              stacks = [
                (call { })
                (call {
                  harness = pkgs.writeShellScriptBin "claude" "";
                  modelRoles = { default = "qwen3-8b"; };
                  modelSampling = { qwen3-8b = { temperature = 0.6; }; };
                  inherit gateway;
                })
              ];
              # Stands in for agent-stacks and prints the variable.
              fakeAgentStacks = pkgs.writeShellScript "agent-stacks-fake" ''
                printf '%s\n' "$AGENT_STACKS_STACK_FILE"
              '';
            in
            pkgs.runCommand "stack-skips-stack-file" { } (''
              unset AGENT_STACKS_STACK_FILE
              export AGENT_STACKS_BIN=${fakeAgentStacks}
              expect() {
                if [ "$3" != "$2" ]; then
                  echo "$1: launch got AGENT_STACKS_STACK_FILE='$3', want '$2'"
                  exit 1
                fi
              }
            '' + nixpkgs.lib.concatMapStrings (stack: ''
              launcher=${stack}/bin/skip-stack
              expect "$launcher, unset" none "$($launcher)"
              expect "$launcher, empty" none "$(AGENT_STACKS_STACK_FILE= $launcher)"
              expect "$launcher, a path" /elsewhere/stack.json \
                "$(AGENT_STACKS_STACK_FILE=/elsewhere/stack.json $launcher)"
            '') stacks + ''
              touch $out
            '');

          # modelRoles reaches launch as AGENT_STACKS_MODEL_ROLES, which
          # the launcher exports (agent-stacks ADR 0054, "Launch runs
          # each model role on the model the stack declares"); a stack with
          # none does not export it, and a role or model that cannot be
          # written into the variable fails evaluation.
          stack-model-roles =
            let
              lib' = mkLib pkgs;
              call = modelRoles: lib'.mkAgentStack {
                name = "roles-stack";
                harness = "claude";
                inherit modelRoles;
              };
              stack = call { default = "qwen3-8b"; haiku = "qwen3-0.6b"; };
              none = call { };
              refused = r: !(builtins.tryEval (call r).drvPath).success;
            in
            assert stack.passthru.agentStack.modelRoles.haiku == "qwen3-0.6b";
            assert refused { haiku = "a,b"; };
            assert refused { "hai ku" = "a"; };
            # Any whitespace, not only a space, tab or newline.
            assert refused { haiku = "a\rb"; };
            assert refused { haiku = builtins.fromJSON ''"a\u000bb"''; };
            assert refused { haiku = builtins.fromJSON ''"a\u000cb"''; };
            assert refused { haiku = ""; };
            assert refused { haiku = 1; };
            assert refused [ "haiku" ];
            pkgs.runCommand "stack-model-roles" { } ''
              grep -qx "export AGENT_STACKS_MODEL_ROLES='default=qwen3-8b,haiku=qwen3-0.6b'" \
                ${stack}/bin/roles-stack
              # `! grep` cannot fail a script under set -e.
              if grep -q AGENT_STACKS_MODEL_ROLES ${none}/bin/roles-stack; then
                echo "a stack with no modelRoles exports AGENT_STACKS_MODEL_ROLES"
                exit 1
              fi
              touch $out
            '';

          # modelSampling reaches launch as AGENT_STACKS_MODEL_SAMPLING, a
          # JSON object the launcher exports (agent-stacks ADR 0076,
          # "Launch hands the agent each model's sampling settings"); a
          # stack with none does not export it, and a setting launch does
          # not know fails evaluation.
          stack-model-sampling =
            let
              lib' = mkLib pkgs;
              call = modelSampling: lib'.mkAgentStack {
                name = "sampling-stack";
                harness = "pi";
                inherit modelSampling;
              };
              stack = call { inkling = { temperature = 0.6; topK = null; }; };
              none = call { };
              refused = s: !(builtins.tryEval (call s).drvPath).success;
            in
            assert stack.passthru.agentStack.modelSampling.inkling.temperature == 0.6;
            assert refused { inkling = { top_k = 20; }; };
            assert refused { inkling = { temperature = "hot"; }; };
            # The ranges launch holds them to (agent-stacks-cli,
            # model/sampling.rs): checked at build instead.
            assert !(refused { inkling = { temperature = 0; topP = 1; topK = 0; minP = 0.05; }; });
            assert !(refused { inkling = { temperature = 1.5; topP = 0; topK = 40; minP = 1; }; });
            assert refused { inkling = { temperature = -0.1; }; };
            assert refused { inkling = { topP = 1.5; }; };
            assert refused { inkling = { minP = -1; }; };
            assert refused { inkling = { topK = 20.0; }; };
            assert refused { inkling = { topK = -1; }; };
            assert refused { inkling = 0.6; };
            assert refused [ "inkling" ];
            pkgs.runCommand "stack-model-sampling" { } ''
              grep -qxF "export AGENT_STACKS_MODEL_SAMPLING='{\"inkling\":{\"temperature\":0.6,\"topK\":null}}'" \
                ${stack}/bin/sampling-stack
              if grep -q AGENT_STACKS_MODEL_SAMPLING ${none}/bin/sampling-stack; then
                echo "a stack with no modelSampling exports AGENT_STACKS_MODEL_SAMPLING"
                exit 1
              fi
              touch $out
            '';

          # A stack's models are links into share/agent-models/, and its
          # gateway's serve is wrapped as bin/<name>-gateway over them
          # (ADR 0031). Evaluation refuses a model the gateway cannot
          # load, a role naming a model the stack does not carry, and
          # anything in `models` or `gateway` that is not one.
          stack-models =
            let
              lib' = mkLib pkgs;
              # buildAgentModel over a 145-byte GGUF header kept in this
              # repository: fetchurl hands back the local file, so
              # nothing is downloaded.
              buildLocalModel = pkgs.callPackage ./lib/build-agent-model.nix {
                agent-stacks = (mkPackages pkgs).agent-stacks;
                fetchurl = _: ./tests/mk-agent-stack/tiny.gguf;
              };
              model = extra: buildLocalModel ({
                name = "tiny";
                source = {
                  hub = "huggingface";
                  repo = "example/tiny";
                  revision = "0000000000000000000000000000000000000000";
                };
                files = [{
                  path = "tiny.gguf";
                  sha256 = "5aa63cb3dbda5050c6b588f9473f310c2ff1578bf60d7659555d42dd9bccbb99";
                }];
              } // extra);
              tiny = model { };
              # A gateway that prints its arguments, for the systems
              # this flake builds.
              gateway = formats: (pkgs.writeShellScriptBin "agent-gateway-fake" ''
                printf '%s\n' "$@"
              '').overrideAttrs (old: {
                passthru = (old.passthru or { }) // {
                  agentGateway = { inherit formats; platforms = systems; };
                };
              });
              gguf = gateway [ "gguf" ];
              call = extra: lib'.mkAgentStack ({
                name = "models-stack";
                harness = "claude";
                models = [ tiny ];
                gateway = gguf;
                modelRoles = { default = "tiny"; };
              } // extra);
              stack = call { };
              refused = extra: !(builtins.tryEval (call extra).drvPath).success;
              gateways = mkPackages pkgs;
              router = gateway [ ];
              routed = call {
                models = [ ];
                gateway = router;
                modelRoles = { default = "coder"; haiku = "fast"; };
              };
            in
            assert stack.passthru.agentStack.models == [ "tiny" ];
            # A format the gateway does not load.
            assert refused { gateway = gateway [ "mlx" ]; };
            # A model on no platform the gateway runs on.
            assert refused { models = [ (model { meta.platforms = [ "riscv64-linux" ]; }) ]; };
            # A role naming a model the stack does not carry.
            assert refused { modelRoles = { default = "qwen3-8b"; }; };
            # Sampling settings for a model the stack does not carry.
            assert refused { modelSampling = { qwen3-8b = { temperature = 0.6; }; }; };
            assert !(refused { modelSampling = { tiny = { temperature = 0.6; }; }; });
            assert refused { models = [ tiny tiny ]; };
            # One package, not a list: refused by mkAgentStack's own
            # message, which tryEval catches, and not by Nix's type
            # error, which it would not.
            assert refused { models = tiny; };
            assert refused { models = [ gguf ]; };
            assert refused { gateway = pkgs.hello; };
            assert refused { gateway = "agent-gateway-llama-cpp"; };
            # The real gateways say what they load.
            assert gateways.agent-gateway-llama-cpp.passthru.agentGateway.formats == [ "gguf" ];
            assert gateways.agent-gateway-omlx.passthru.agentGateway.formats == [ "mlx" ];
            assert gateways.agent-gateway-ollama.passthru.agentGateway.formats == [ "gguf" ];
            # The CUDA build is Linux only, and says it has CUDA,
            # evaluated without building (or instantiating) it.
            assert gateways.agent-gateway-llama-cpp-cuda.passthru.agentGateway == {
              formats = [ "gguf" ];
              platforms = [ "x86_64-linux" "aarch64-linux" ];
              acceleration = [ "cuda" ];
            };
            assert gateways.agent-gateway-llama-cpp.passthru.agentGateway.acceleration
              == nixpkgs.lib.optional pkgs.stdenv.hostPlatform.isDarwin "metal";
            # A router loads no model files: it carries none, and its
            # roles name the aliases its config lists.
            assert gateways.agent-gateway-litellm.passthru.agentGateway.formats == [ ];
            assert refused { gateway = router; };
            assert routed.passthru.agentStack.models == [ ];
            pkgs.runCommand "stack-models" { } ''
              # Linked, never copied.
              [ -L ${stack}/share/agent-models/tiny ]
              [ "$(readlink ${stack}/share/agent-models/tiny)" = \
                ${tiny}/share/agent-models/tiny ]
              [ -f ${stack}/share/agent-models/tiny/model.json ]
              grep -qx "export AGENT_STACKS_GATEWAY=${gguf}/bin/agent-gateway-fake" \
                ${stack}/bin/models-stack
              grep -qx "export AGENT_STACKS_MODEL_ROLES='default=coder,haiku=fast'" \
                ${routed}/bin/models-stack
              # The launcher never starts the gateway.
              if grep -q serve ${stack}/bin/models-stack; then
                echo "the launcher starts the gateway"
                exit 1
              fi
              ${stack}/bin/models-stack-gateway --listen 127.0.0.1:9 > args
              printf '%s\n' serve ${stack}/share/agent-models --listen 127.0.0.1:9 > want
              diff want args
              touch $out
            '';

          # The agent-gateway-* packages' shared serve, with a stub server
          # that does what no real one in their builds can be made to:
          # ignore SIGTERM, never answer, or fail a reload. Run here
          # because the packages' own contract tests build only where
          # their server does.
          agent-gateway-serve = pkgs.runCommand "agent-gateway-serve" {
            nativeBuildInputs = [ pkgs.python3 ];
            __darwinAllowLocalNetworking = true;
          } ''
            python3 -I ${./tests/agent-gateway/serve_test.py} ${./lib/agent-gateway}
            touch $out
          '';

          # The reference tells readers to attach postAssemble with
          # overrideAttrs. This is the check that sentence promises:
          # the hook runs on the assembled tree, and passthru survives
          # the override so downstream composition still works.
          override-hook =
            let
              lib' = mkLib pkgs;
              src = pkgs.runCommand "override-src" { } ''
                mkdir -p $out/skills/one
                printf -- '---\nname: one\ndescription: Does things.\n---\nBody.\n' \
                  > $out/skills/one/SKILL.md
              '';
              base = lib'.buildAgentPlugin {
                name = "overridable";
                inherit src;
                sourceUrl = "https://example.test/overridable";
                manifest = {
                  "$schema" = "https://agent-plugins.org/schemas/1.1.0/plugin.schema.json";
                  name = "overridable";
                };
                skills.one = "skills/one";
                requiredRuntimes = [ ];
              };
              hooked = base.overrideAttrs (old: {
                postAssemble = (old.postAssemble or "") + ''
                  printf 'hooked\n' > "$dest/MARKER"
                '';
              });
              pinned = lib'.buildAgentPlugin {
                name = "caveman";
                src = {
                  owner = "juliusbrussee";
                  repo = "caveman";
                  rev = "15581d14007fd01fb3f132016741962f34936ca2";
                  hash = "sha256-GuCK3oy0DsMOQq7gHjIY/aeaukJcTvelfg+tp7R7Du4=";
                };
                sourceUrl = "https://github.com/juliusbrussee/caveman";
                manifest = {
                  "$schema" = "https://agent-plugins.org/schemas/1.1.0/plugin.schema.json";
                  name = "caveman";
                };
                skills.cavecrew = "skills/cavecrew";
                requiredRuntimes = [ ];
              };
              yes = b: nixpkgs.lib.boolToString b;
            in
            pkgs.runCommand "override-hook" { } ''
              p=${hooked}/share/agent-plugins/overridable
              [ "$(cat $p/MARKER)" = hooked ]
              [ -f $p/plugin.json ]
              [ "${hooked.passthru.agentPlugin.name}" = overridable ]
              [ "${yes (hooked.passthru.agentPlugin.skills == [ "one" ])}" = true ]
              [ "${hooked.meta.category}" = agent-plugin ]
              [ "${yes (base.passthru.agentPlugin.rev == null)}" = true ]
              [ "${yes (base.passthru.agentPlugin.hash == null)}" = true ]
              [ "${pinned.passthru.agentPlugin.rev}" = \
                15581d14007fd01fb3f132016741962f34936ca2 ]
              touch $out
            '';

          # A preserved default.nix block appends to the hooks rather
          # than replacing them, so both have to exist even when no
          # package has set them. Without the empty defaults in
          # build-agent-plugin.nix this fails to evaluate.
          old-hooks-exist = ((mkPackages pkgs).agent-plugin-avoid-ai-writing.overrideAttrs (old: {
            nativeBuildInputs = old.nativeBuildInputs ++ [ pkgs.jq ];
            postAssemble = old.postAssemble + ''
              jq --version > /dev/null
            '';
          })).overrideAttrs (_: { pname = "old-hooks-exist"; });

          # Every key agent-stacks import writes is a builder formal (ADR
          # 0016), or the first replay carrying it fails on main.
          call-keys-declared =
            let
              # The file, not the callPackage'd value, which is not a function.
              formals = builtins.functionArgs (import ./lib/build-agent-plugin.nix {
                inherit (pkgs) lib stdenvNoCC;
                inherit pkgs;
                agent-stacks = null;
              });
              # `pi` joins with the builder that builds pi packages, the
              # one taking piForCheck: an import older than it neither
              # writes the key nor the builder that reads it.
              written = [
                "name" "version" "src" "sourceUrl" "manifest" "skills" "requiredRuntimes"
                "dependencies" "defaultDependencies" "pluginRootPaths" "ignoredPaths" "mcpServers"
                "hooks" "meta" "import"
              ] ++ nixpkgs.lib.optional builderTakesPi "pi";
              missing = builtins.filter (k: !(formals ? ${k})) written;
            in
            if missing != [ ] then
              throw ("buildAgentPlugin declares no formal for: "
                + builtins.concatStringsSep ", " missing
                + "; agent-stacks import writes these keys into default.json")
            else
              pkgs.runCommand "call-keys-declared" { } ''
                touch $out
              '';

          # notPackages is a hand-maintained judgement against a set
          # that grows daily, so it needs a tripwire rather than a
          # convention. meta.mainProgram is the signal — every package
          # worth publishing has one — but it is used to ask a question,
          # never to filter: a new attribute without one fails this
          # check by name, and a human decides. Nothing is ever dropped
          # from the catalog without someone seeing it. ADR 0015.
          re-export-is-packages =
            let
              scope = (llmAgentsPkgsFor pkgs.stdenv.hostPlatform.system).llm-agents;
              suspect = name:
                let p = scope.${name}; in
                !(builtins.elem name notPackages)
                && !(builtins.elem name notPackagesExempt)
                && nixpkgs.lib.isDerivation p
                && nixpkgs.lib.meta.availableOn pkgs.stdenv.hostPlatform p
                && !(p.meta.broken or false)
                && !(p.meta ? mainProgram);
              unclassified = builtins.filter suspect (builtins.attrNames scope);
            in
            pkgs.runCommand "re-export-is-packages" { } (
              if unclassified == [ ] then "touch $out"
              else ''
                cat >&2 <<'MSG'
                These attributes of llm-agents.nix have no meta.mainProgram and
                are not listed in notPackages in flake.nix:

                  ${builtins.concatStringsSep "\n  " unclassified}

                A missing mainProgram usually means the attribute is a setup
                hook, a builder or a toolchain rather than a package this set
                should publish; add it to notPackages. If it is a real package
                whose packager simply omitted the field, leave it published and
                add it to notPackagesExempt instead.
                MSG
                exit 1
              ''
            );

        };
    in
    {
      packages = forAllSystems mkAllPackages;

      # The gates, not the packages: CI runs `nix flake check` on every
      # pull request and both update workflows run it hourly, and a
      # package belongs to Hydra, which builds packages.* for every
      # system. A package that stops building is Hydra's to report, and
      # an evaluation error is still caught here, because flake check
      # evaluates packages.* whether or not it builds them.
      checks = forAllSystems mkGates;
      lib = forAllSystems mkLib;

      # What Hydra builds. packages.* is published to the agent-stacks
      # catalog; checks.* builds as a gate and is never published. The
      # jobset configuration lives in deltaops doc/hydra-jobsets.md,
      # because Hydra jobsets are configured in its web UI.
      hydraJobs = {
        packages = nixpkgs.lib.genAttrs systems (system:
          mkAllPackages (pkgsFor system));

        # The same gates `checks` exposes. packages.* above already
        # builds every package, so naming them here too would double
        # the jobset for no extra coverage.
        checks = nixpkgs.lib.genAttrs systems (system: mkGates (pkgsFor system));
      };
    };
}
