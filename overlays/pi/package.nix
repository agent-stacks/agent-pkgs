# pi, built from its git tag with agent-stacks' patches. ADR 0033.
#
# The output matches llm-agents.nix's pi: a Bun binary compiled like
# upstream's build:binary script, in the release layout under
# libexec/pi/, behind a wrapper that sets PI_PACKAGE_DIR,
# PI_SKIP_VERSION_CHECK and PI_TELEMETRY and puts fd and ripgrep on
# PATH. What differs is where the code comes from: the TypeScript at
# the tag, patched, then built the way upstream's own nix/package.nix
# builds it.
{
  lib,
  stdenv,
  src,
  bun,
  fd,
  fetchurl,
  formatelf,
  importNpmLock,
  jq,
  libxcb,
  makeWrapper,
  nodejs_22,
  rcodesign,
  ripgrep,
  versionCheckHook,
  versionCheckHomeHook,
}:

let
  # Raised by one whenever the patches change while the tag does not,
  # and reset to 1 on a bump. agent-stacks reads the suffix to know
  # the flags are there.
  patchLevel = 1;

  upstreamVersion = (lib.importJSON (src + "/packages/coding-agent/package.json")).version;
  version = "${upstreamVersion}+agentstacks.${toString patchLevel}";

  # agent-stacks needs pi's built-in MCP extension and
  # pi.registerMcpServer, which arrived in 0.99.0.
  minimumVersion = "0.99.0";

  # One file per change, applied in this order. A bump whose rebase
  # fails names the change that no longer applies.
  patches = map (name: builtins.path {
    path = ./. + "/${name}";
    inherit name;
  }) [
    "help-names-the-build.patch"
    "mcp-config.patch"
    "cli-resources-first.patch"
    "collisions-printed.patch"
    "resources-command.patch"
  ];

  nativeTargets = {
    aarch64-darwin = "darwin-arm64";
    aarch64-linux = "linux-arm64";
    x86_64-linux = "linux-x64";
  };
  nativeTarget =
    nativeTargets.${stdenv.hostPlatform.system}
      or (throw "Unsupported pi platform: ${stdenv.hostPlatform.system}");
  nativePlatform = if stdenv.hostPlatform.isDarwin then "darwin" else "linux";
  nativeFile = "${nativePlatform}-platform${lib.optionalString stdenv.hostPlatform.isLinux "-x11"}.node";

  # The model catalog the tag pins, as upstream's nix/package.nix
  # fetches it. Building offline bakes it into pi-ai.
  modelCatalogPin = lib.importJSON (src + "/nix/model-catalog.json");
  modelCatalog = fetchurl {
    name = "pi-model-catalog.json";
    url = "https://pi.dev/api/models/revisions/${modelCatalogPin.revision}?types=chat,image,classifier";
    sha256 = lib.removePrefix "sha256-" modelCatalogPin.revision;
  };
in
assert lib.assertMsg (lib.versionAtLeast upstreamVersion minimumVersion)
  "pi-src is pi ${upstreamVersion}; agent-stacks needs ${minimumVersion} or later";
stdenv.mkDerivation {
  pname = "pi";
  inherit version src patches;

  # The patches change TypeScript only, so the lockfile at the tag is
  # the one to install from, and reading it needs no build.
  npmDeps = importNpmLock { npmRoot = src; };
  npmRebuildFlags = [ "--ignore-scripts" ];

  nativeBuildInputs = [
    bun
    importNpmLock.npmConfigHook
    jq
    makeWrapper
    nodejs_22
  ]
  ++ lib.optional stdenv.hostPlatform.isLinux formatelf
  ++ lib.optional stdenv.hostPlatform.isDarwin rcodesign;

  buildInputs = lib.optional stdenv.hostPlatform.isLinux libxcb;

  buildPhase = ''
    runHook preBuild

    node packages/ai/scripts/hydrate-model-catalog.ts ${modelCatalog}
    npm run build:offline

    # Upstream's build:binary, with package.json autoloaded as
    # llm-agents.nix does: extension dependencies that declare only
    # main or exports do not resolve otherwise (earendil-works/pi#9817).
    (
      cd packages/coding-agent
      bun build --compile \
        --no-compile-autoload-bunfig \
        --no-compile-autoload-dotenv \
        --compile-autoload-package-json \
        ./dist/bun/cli.js \
        ./src/utils/image-resize-worker.ts \
        ./src/extensions/codemode/worker.ts \
        --outfile dist/pi
    )

    runHook postBuild
  '';

  # The release layout of upstream's scripts/build-binaries.sh. pi
  # reads its version from the package.json beside the binary, so that
  # is where the suffix goes.
  installPhase = ''
    runHook preInstall

    pkgdir=$out/libexec/pi
    mkdir -p $out/bin $pkgdir/theme $pkgdir/assets \
      $pkgdir/native/${nativePlatform}/prebuilds

    cd packages/coding-agent
    cp dist/pi $pkgdir/
    jq --arg version ${lib.escapeShellArg version} '.version = $version' \
      package.json > $pkgdir/package.json
    cp README.md CHANGELOG.md $pkgdir/
    cp -r ../tui/native/${nativePlatform}/prebuilds/${nativeTarget} \
      $pkgdir/native/${nativePlatform}/prebuilds/
    cp ../../node_modules/@silvia-odwyer/photon-node/photon_rs_bg.wasm $pkgdir/
    cp dist/modes/interactive/theme/*.json $pkgdir/theme/
    cp dist/modes/interactive/assets/* $pkgdir/assets/
    cp -r dist/core/export-html $pkgdir/
    cp -r docs examples $pkgdir/
    # The npm tarball leaves these out, and so does this layout.
    find $pkgdir/examples -name node_modules -prune -exec rm -rf {} +
    find $pkgdir/examples -name .gitignore -delete
    # Keep patchShebangs from pulling node into the closure through the
    # shipped example scripts.
    find $pkgdir -name '*.js' -exec chmod -x {} +

    makeWrapper $pkgdir/pi $out/bin/pi \
      --prefix PATH : ${lib.makeBinPath [ fd ripgrep ]} \
      --set PI_PACKAGE_DIR $pkgdir \
      --set PI_SKIP_VERSION_CHECK 1 \
      --set PI_TELEMETRY 0

    runHook postInstall
  '';

  # As llm-agents.nix does: fixup can invalidate the signature bun
  # writes, and bun's own is rejected by newer macOS.
  postFixup = lib.optionalString stdenv.hostPlatform.isDarwin ''
    rcodesign sign --code-signature-flags linker-signed $out/libexec/pi/pi
  '';

  # bun build --compile appends pi's bundle to the bun runtime; strip on
  # Linux drops it, leaving a binary that answers as bun itself.
  dontStrip = true;

  doInstallCheck = true;
  nativeInstallCheckInputs = [
    jq
    versionCheckHook
    versionCheckHomeHook
  ];

  # versionCheckHook finds the version in the output; this asks for the
  # whole line, so a lost suffix fails too. Each patch adds its own
  # check below.
  postInstallCheck = ''
    ${bun}/bin/bun --eval 'require(process.argv[1])' \
      "$out/libexec/pi/native/${nativePlatform}/prebuilds/${nativeTarget}/${nativeFile}"

    printed=$($out/bin/pi --version < /dev/null)
    if [[ $printed != ${lib.escapeShellArg version} ]]; then
      echo "pi --version printed '$printed', not '${version}'" >&2
      exit 1
    fi
    if ! $out/bin/pi --help < /dev/null | grep -q "agent-stacks' build of pi"; then
      echo "pi --help does not name agent-stacks' build" >&2
      exit 1
    fi

    # Every check below runs pi in a fresh HOME and agent dir.
    fresh_home() {
      export HOME=$(mktemp -d)
      export PI_CODING_AGENT_DIR=$HOME/.pi/agent
      mkdir -p $PI_CODING_AGENT_DIR
    }

    # A fresh HOME whose stack has a skill and an MCP server that each
    # share a name with the user's: dupskill and probe.
    clashing_stack() {
      fresh_home
      for dir in $PI_CODING_AGENT_DIR/skills/dupskill $HOME/stack/dupskill; do
        mkdir -p $dir
        printf -- '---\nname: dupskill\ndescription: probe\n---\nprobe\n' > $dir/SKILL.md
      done
      echo '{"mcpServers":{"probe":{"command":"user-probe"}}}' > $PI_CODING_AGENT_DIR/mcp.json
      echo '{"mcpServers":{"probe":{"command":"stack-probe"}}}' > $HOME/stack.json
    }

    # mcp-config.patch: a --mcp-config server is in the cli scope and
    # shadows the user's server of the same name.
    clashing_stack
    listed=$($out/bin/pi mcp list --json --mcp-config $HOME/stack.json < /dev/null || true)
    if ! jq -e '.servers[] | select(.name == "probe")
        | .scope == "cli" and .transport == "stack-probe" and .shadows[0].scope == "global"' \
        <<< "$listed" > /dev/null; then
      echo "pi mcp list --mcp-config did not rank the file's server first:" >&2
      echo "$listed" >&2
      exit 1
    fi

    # mcp-config.patch: a --mcp-config file pi cannot read is an error
    # on stderr in print mode, and the run stops.
    fresh_home
    if $out/bin/pi -p --offline --mcp-config $HOME/missing.json hi \
        < /dev/null 2> $HOME/stderr > /dev/null \
        || ! grep -q "missing.json: --mcp-config file does not exist" $HOME/stderr; then
      echo "print mode did not report a missing --mcp-config file:" >&2
      cat $HOME/stderr >&2
      exit 1
    fi

    # mcp-config.patch: a --mcp-config server cannot use a provider's
    # auth, which only the global mcp.json may, as for a project file.
    fresh_home
    echo '{"mcpServers":{"radius":{"url":"https://radius.example/mcp","auth":{"provider":"anthropic"}}}}' \
      > $HOME/auth.json
    if $out/bin/pi -p --offline --mcp-config $HOME/auth.json hi \
        < /dev/null 2> $HOME/stderr > /dev/null \
        || ! grep -q 'server "radius": auth is only allowed in the global mcp.json' $HOME/stderr; then
      echo "print mode took provider auth from a --mcp-config file:" >&2
      cat $HOME/stderr >&2
      exit 1
    fi

    # mcp-config.patch: --mcp-config loads built-in MCP past -ne and a
    # "-builtin:mcp" setting, and --no-mcp still turns it off.
    fresh_home
    echo '{"mcpServers":{"probe":{"command":"stack-probe"}}}' > $HOME/stack.json
    echo '{"extensions":["-builtin:mcp"]}' > $PI_CODING_AGENT_DIR/settings.json
    mcp_loaded() {
      $out/bin/pi resources --json --offline "$@" < /dev/null 2> /dev/null | jq -e .mcp.loaded
    }
    if ! mcp_loaded -ne --mcp-config $HOME/stack.json > /dev/null; then
      echo "--mcp-config did not load built-in MCP past -ne and -builtin:mcp" >&2
      exit 1
    fi
    if [[ $(mcp_loaded --no-mcp --mcp-config $HOME/stack.json || true) != false ]]; then
      echo "--no-mcp did not turn off built-in MCP loaded by --mcp-config" >&2
      exit 1
    fi
    if [[ $(mcp_loaded || true) != false ]]; then
      echo "a -builtin:mcp setting no longer turns off built-in MCP without --mcp-config" >&2
      exit 1
    fi

    # cli-resources-first.patch: the help says the three flags rank first.
    fresh_home
    help=$($out/bin/pi --help < /dev/null)
    for kind in skill "prompt template" theme; do
      if ! grep -q "wins over a same-named $kind" <<< "$help"; then
        echo "pi --help does not say the stack's $kind ranks first" >&2
        exit 1
      fi
    done

    # cli-resources-first.patch: a --skill skill wins over the user's
    # skill of the same name.
    clashing_stack
    commands=$(echo '{"type":"get_commands"}' \
      | $out/bin/pi --mode rpc --no-session --offline --skill $HOME/stack/dupskill 2> /dev/null)
    if ! jq -e --arg want $HOME/stack/dupskill/SKILL.md \
        'select(.command == "get_commands") | .data.commands[]
          | select(.name == "skill:dupskill") | .sourceInfo.path == $want' \
        <<< "$commands" > /dev/null; then
      echo "a --skill skill did not win over the user's of the same name:" >&2
      echo "$commands" >&2
      exit 1
    fi

    # collisions-printed.patch: print mode reports a skill clash and an
    # MCP server clash on stderr. Without a model it stops right after.
    clashing_stack
    printed=$($out/bin/pi -p probe --no-session --offline \
      --skill $HOME/stack/dupskill --mcp-config $HOME/stack.json 2>&1 < /dev/null || true)
    for clash in 'skill "dupskill" from' 'MCP server "probe" from'; do
      if [[ $printed != *"$clash"* ]]; then
        echo "print mode did not report the clash '$clash':" >&2
        echo "$printed" >&2
        exit 1
      fi
    done

    # resources-command.patch: pi resources --json lists the stack's
    # skill and server, with what each shadows, without a model.
    clashing_stack
    report=$($out/bin/pi resources --json --offline \
      --skill $HOME/stack/dupskill --mcp-config $HOME/stack.json < /dev/null 2> /dev/null)
    if ! jq -e --arg skill $HOME/stack/dupskill/SKILL.md '
        (.skills[] | select(.name == "dupskill") | .path == $skill and (.shadows | length) == 1)
        and (.mcp.servers[] | select(.name == "probe") | .scope == "cli" and .shadows[0].scope == "global")' \
        <<< "$report" > /dev/null; then
      echo "pi resources --json did not list the stack's skill and server:" >&2
      echo "$report" >&2
      exit 1
    fi
  '';

  passthru = {
    inherit upstreamVersion patchLevel;
    category = "AI Coding Agents";
  };

  meta = {
    description = "A terminal-based coding agent with multi-model support, with agent-stacks' patches";
    homepage = "https://github.com/earendil-works/pi";
    changelog = "https://github.com/earendil-works/pi/releases";
    license = lib.licenses.mit;
    sourceProvenance = with lib.sourceTypes; [
      fromSource
      binaryNativeCode
    ];
    platforms = builtins.attrNames nativeTargets;
    mainProgram = "pi";
  };
}
