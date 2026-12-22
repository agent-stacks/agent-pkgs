# mkAgentStack — compose plugins and one harness into a runnable stack.
#
#   $out/share/agent-plugins/<plugin>/   the neutral spec layout
#   $out/share/agent-models/<model>      a link to each model package
#   $out/bin/<name>                      launcher
#   $out/bin/<name>-gateway              the gateway's serve, when given
#
# A stack runs exactly one agent. Several agents means several stacks
# installed into one environment. All harness adaptation happens at
# launch time in `agent-stacks launch`, so nothing here is per-harness.
{ lib
, stdenvNoCC
, runtimeShell
, jq
  # The agent-stacks package the launcher runs.
  # agent-pkgs binds pkgs/agent-stacks here; null falls back to PATH
  # resolution, which is what a consumer without the package gets.
, defaultAgentStacks ? null
}:

{ name
  # "claude" (resolved from PATH), a path, or a package
, harness ? null
, plugins ? [ ]
  # Override the agent-stacks CLI this stack runs.
, agentStacks ? defaultAgentStacks
  # The model the agent uses for each of its roles, by role: the
  # agent's own role names (`default`, and claude's `fable`, `opus`,
  # `sonnet`, `haiku`, `subagent`) to a model's name. agent-stacks
  # launch reads it from AGENT_STACKS_MODEL_ROLES (agent-stacks ADR
  # 0054, "Launch runs each model role on the model the stack
  # declares", in the series it restarted on 2026-11-17), from
  # 0.10.0-331 on, which pkgs/agent-stacks pins.
, modelRoles ? { }
  # The sampling settings the stack sets for its models, over the ones
  # each model recommends in its model.json: a model's name to its
  # `temperature`, `topP`, `topK` and `minP`, a null removing one.
  # agent-stacks launch reads it from AGENT_STACKS_MODEL_SAMPLING
  # (agent-stacks ADR 0076, "Launch hands the agent each model's
  # sampling settings"); a launch that predates it ignores it.
, modelSampling ? { }
  # Model packages built by buildAgentModel, each linked, never
  # copied, into share/agent-models/<name>/ (ADR 0031).
, models ? [ ]
  # An agent-gateway-* package to serve them. bin/<name>-gateway runs
  # its serve over the stack's models, and the launcher exports its
  # binary as AGENT_STACKS_GATEWAY; the launcher never starts it.
, gateway ? null
  # Removed: a stack no longer has an audit output. Accepted here only
  # so that passing it fails with the reason below rather than Nix's
  # "called with unexpected argument".
, audit ? null
}@args:

let
  # Every name `agent-stacks launch` takes, exactly: its agents, then
  # its desktop apps (`supported_names` in agent-stacks'
  # crates/agent-stacks/src/launch/agent.rs). The flake's stack-agents
  # check holds the same list.
  knownAdapters = [
    "agent-deck"
    "claude"
    "codex"
    "opencode"
    "opencode2"
    "pi"
    "codex-desktop"
    "claude-code-desktop"
  ];

  # Resolve the harness to an adapter name plus, when the harness was
  # pinned, the bin directory to prepend to PATH. meta.mainProgram is
  # the only package-side source: listing the package's bin/ would
  # force it to build during evaluation.
  harnessInfo =
    if harness == null then
      throw ''
        mkAgentStack: stack '${name}' has no harness.
        A stack runs exactly one agent:
          harness = "claude";      # resolved from the consumer's PATH
          harness = claude-code;   # pinned, with its own runtime
      ''
    else if lib.isDerivation harness then
      {
        adapter = harness.meta.mainProgram or (throw ''
          mkAgentStack: harness package has no meta.mainProgram, so the
          agent it provides cannot be named. Pass the binary instead:
            harness = "''${pkgs.claude-code}/bin/claude";
        '');
        pinDir = "${harness}/bin";
      }
    else if builtins.isString harness && lib.hasInfix "/" harness then
      { adapter = baseNameOf harness; pinDir = dirOf harness; }
    else if builtins.isString harness then
      { adapter = harness; pinDir = null; }
    else
      throw ''
        mkAgentStack: harness must be the agent's name, a path to its
        binary written as a string, or a package. A Nix path literal such
        as ./result/bin/claude is not accepted: it would copy that one
        file into the store without the rest of its package.
      '';

  adapter =
    if lib.elem harnessInfo.adapter knownAdapters then harnessInfo.adapter
    else throw ''
      mkAgentStack: '${harnessInfo.adapter}' is not an agent agent-stacks
      can launch. Known agents: ${lib.concatStringsSep ", " knownAdapters}
    '';

  # The launcher runs the agent-stacks CLI it was built against, so a
  # stack carries its own agent in its closure rather than hoping the
  # consumer has one on PATH. Precedence at runtime, highest first:
  # AGENT_STACKS_BIN, then the deprecated FLOX_AGENT_BIN (kept so an
  # existing stack override does not break), then this baked-in default.
  # With no package bound, the default name resolves from PATH as before.
  agentStacksDefault =
    if agentStacks == null then "agent-stacks"
    else lib.getExe' agentStacks "agent-stacks";
  agentStacksBin =
    ''"''${AGENT_STACKS_BIN:-''${FLOX_AGENT_BIN:-${agentStacksDefault}}}"'';

  # builtins.placeholder gives this output's final store path, so the
  # script can name its own share directory without any substitution.
  launcherText = ''
    #!${runtimeShell}
    set -eu
  ''
  + lib.optionalString (harnessInfo.pinDir != null) ''
    export PATH="${harnessInfo.pinDir}:$PATH"
  ''
  + lib.optionalString (checkedModelRoles != { }) ''
    export AGENT_STACKS_MODEL_ROLES=${lib.escapeShellArg modelRolesValue}
  ''
  + lib.optionalString (checkedModelSampling != { }) ''
    export AGENT_STACKS_MODEL_SAMPLING=${lib.escapeShellArg (builtins.toJSON checkedModelSampling)}
  ''
  + lib.optionalString (checkedGateway != null) ''
    export AGENT_STACKS_GATEWAY=${lib.escapeShellArg gatewayBin}
  ''
  # A built stack already says what it runs, so it takes no settings
  # from the project's stack.json: `none` tells launch to read none
  # (agent-stacks spec, Proposal 0007, rules 2.2 and 2.3, and
  # agent-stacks ADR 0075, both still open). A value already set is
  # kept, and an empty one counts as unset, as it does in agent-stacks.
  # Launch reads stack.json from 0.10.0-654 on, and the
  # build pkgs/agent-stacks pins is one; an older one ignores the
  # variable.
  + ''
    export AGENT_STACKS_STACK_FILE="''${AGENT_STACKS_STACK_FILE:-none}"
    exec ${agentStacksBin} \
      --dir "${builtins.placeholder "out"}/share" \
      launch ${adapter} -- "$@"
  '';

  # A role and a model name are each written into one
  # `<role>=<model>,…` value, so neither may hold the separators,
  # whitespace, or nothing. Which roles the agent has, and whether the
  # model is served, launch decides (agent-stacks ADR 0054, "Launch
  # runs each model role on the model the stack declares").
  checkedModelRoles =
    let
      ok = v: builtins.isString v && builtins.match "[^,=[:space:]]+" v != null;
      bad = lib.filterAttrs (role: model: !(ok role && ok model)) modelRoles;
    in
    if !builtins.isAttrs modelRoles then
      throw ''
        mkAgentStack: stack '${name}' passes modelRoles that is not an
        attribute set. Name each role's model:
          modelRoles = { default = "qwen3-8b"; haiku = "qwen3-0.6b"; };
      ''
    else if bad != { } then
      throw ''
        mkAgentStack: stack '${name}' has modelRoles that are not a
        model's name: ${lib.concatStringsSep ", " (lib.attrNames bad)}.
        Each role names a model by a string with no ',', '=' or whitespace.
      ''
    else if models != [ ] && missingRoles != { } then
      throw ''
        mkAgentStack: stack '${name}' has modelRoles naming a model it
        does not carry: ${lib.concatStringsSep ", "
          (lib.mapAttrsToList (role: model: "${role} = ${model}") missingRoles)}.
        The stack's models are: ${lib.concatStringsSep ", " modelNames}.
        Add the model to `models`, or name one of these.
      ''
    else modelRoles;

  # A role names a carried model by its directory or by its ID. With
  # no models, the roles name what the gateway lists, which only
  # launch can see.
  missingRoles = lib.filterAttrs
    (_: model: !(lib.elem model (modelNames ++ modelIds)))
    modelRoles;

  # Each model's settings name only the settings launch takes, each in
  # the range launch holds it to, or null (agent-stacks ADR 0076;
  # agent-stacks-cli model/sampling.rs): a temperature of 0 or more, a
  # topP or minP from 0 to 1, a topK that is a whole number of 0 or
  # more. Checked here too, so a stack that launch would refuse fails
  # to build. A model is named as a role names it.
  samplingSettings = [ "temperature" "topP" "topK" "minP" ];
  samplingRanges = {
    temperature = { fits = v: isNumber v && v >= 0; range = "a number of 0 or more"; };
    topP = { fits = v: isNumber v && v >= 0 && v <= 1; range = "a number from 0 to 1"; };
    minP = { fits = v: isNumber v && v >= 0 && v <= 1; range = "a number from 0 to 1"; };
    topK = { fits = v: builtins.isInt v && v >= 0; range = "a whole number of 0 or more"; };
  };
  isNumber = v: builtins.isInt v || builtins.isFloat v;
  checkedModelSampling =
    let
      okSettings = v: builtins.isAttrs v && lib.all
        (k: lib.elem k samplingSettings && (v.${k} == null || isNumber v.${k}))
        (lib.attrNames v);
      bad = lib.filterAttrs (_: v: !(okSettings v)) modelSampling;
      # "<model>: <setting> is <value>, where it must be <range>", as
      # launch says it.
      outOfRange = lib.concatLists (lib.mapAttrsToList
        (model: v: lib.concatMap
          (k: lib.optional (v.${k} != null && !(samplingRanges.${k}.fits v.${k}))
            "${model}: ${k} is ${builtins.toJSON v.${k}}, where it must be ${samplingRanges.${k}.range}")
          (lib.attrNames v))
        modelSampling);
      missing = lib.filterAttrs
        (model: _: !(lib.elem model (modelNames ++ modelIds)))
        modelSampling;
    in
    if !builtins.isAttrs modelSampling then
      throw ''
        mkAgentStack: stack '${name}' passes modelSampling that is not
        an attribute set. Name each model's settings:
          modelSampling = { qwen3-8b = { temperature = 0.6; topK = 20; }; };
      ''
    else if bad != { } then
      throw ''
        mkAgentStack: stack '${name}' has modelSampling whose settings
        are not ${lib.concatStringsSep ", " samplingSettings}, each a
        number or null: ${lib.concatStringsSep ", " (lib.attrNames bad)}.
      ''
    else if outOfRange != [ ] then
      throw ''
        mkAgentStack: stack '${name}' has modelSampling out of range:
          ${lib.concatStringsSep "\n  " outOfRange}
      ''
    else if models != [ ] && missing != { } then
      throw ''
        mkAgentStack: stack '${name}' has modelSampling naming a model
        it does not carry: ${lib.concatStringsSep ", " (lib.attrNames missing)}.
        The stack's models are: ${lib.concatStringsSep ", " modelNames}.
      ''
    else modelSampling;

  modelRolesValue = lib.concatStringsSep ","
    (lib.mapAttrsToList (role: model: "${role}=${model}") checkedModelRoles);

  modelOf = m:
    m.passthru.agentModel or (throw ''
      mkAgentStack: stack '${name}': '${m.pname or m.name or "<unnamed>"}'
      is not an agent model. Every entry in `models` must come from
      buildAgentModel.
    '');

  # `models`, refused when it is not a list before anything reads it,
  # so a single package gets this message rather than Nix's own.
  modelList =
    if !builtins.isList models then
      throw ''
        mkAgentStack: stack '${name}' passes models that is not a list.
          models = [ qwen3-8b ];
      ''
    else models;

  modelNames = map (m: (modelOf m).name) modelList;
  modelIds = map (m: (modelOf m).id) modelList;

  modelDuplicates = lib.unique
    (lib.filter (n: lib.count (m: m == n) modelNames > 1) modelNames);

  # The gateway's own name, for messages.
  gatewayName = gateway.pname or gateway.name or "<unnamed>";

  gatewayInfo =
    if !lib.isDerivation gateway then
      throw ''
        mkAgentStack: stack '${name}' passes a gateway that is not a
        package. Pass an agent-gateway-* package:
          gateway = agent-gateway-llama-cpp;
      ''
    else
      gateway.passthru.agentGateway or (throw ''
        mkAgentStack: stack '${name}': '${gatewayName}' is not an agent
        gateway: it has no passthru.agentGateway. Pass an
        agent-gateway-* package, such as agent-gateway-llama-cpp.
      '');

  # The gateway package's own binary, which launch and doctor run for
  # describe and status.
  gatewayBin = lib.getExe gateway;

  # A model's format, where evaluation can tell it: the call's
  # `format`, else gguf when a file is a .gguf. Safetensors are mlx or
  # plain safetensors by their config.json, which only the build reads,
  # so for those the build compares model.json's format instead.
  formatOf = am:
    if am.format or null != null then am.format
    else if lib.any (f: lib.hasSuffix ".gguf" f.path) (am.files or [ ]) then "gguf"
    else null;

  # A remote model has no files to serve: launch talks to its endpoint,
  # and the gateway skips it.
  servedModels = lib.filter (m: !((modelOf m).remote or false)) modelList;

  # What the gateway's platforms leave a model to run on.
  sharedPlatforms = m:
    lib.filter (s: lib.meta.availableOn (lib.systems.elaborate s) m)
      gatewayInfo.platforms;

  gatewayProblems = lib.concatMap
    (m:
      let
        am = modelOf m;
        fmt = formatOf am;
      in
      lib.optional (fmt != null && !lib.elem fmt gatewayInfo.formats)
        "model '${am.name}' is ${fmt}, and gateway '${gatewayName}' loads ${
          lib.concatStringsSep ", " gatewayInfo.formats}"
      ++ lib.optional (sharedPlatforms m == [ ])
        "model '${am.name}' runs on none of the platforms gateway '${gatewayName}' runs on (${
          lib.concatStringsSep ", " gatewayInfo.platforms})")
    servedModels;

  # The models whose format only their model.json says.
  buildCheckedModels = lib.filter (m: formatOf (modelOf m) == null) servedModels;

  checkedModels =
    if modelDuplicates != [ ] then
      throw ''
        mkAgentStack: stack '${name}' has duplicate model names: ${
          lib.concatStringsSep ", " modelDuplicates}.
        Each model in a stack must have a unique name.
      ''
    else modelList;

  checkedGateway =
    if gateway == null then null
    else if gatewayProblems != [ ] then
      throw ''
        mkAgentStack: stack '${name}' carries models gateway
        '${gatewayName}' cannot serve:
          ${lib.concatStringsSep "\n  " gatewayProblems}
      ''
    else builtins.seq gatewayInfo gateway;

  linkModel = m:
    let am = modelOf m; in
    ''
      ln -s "${m}/${am.path}" "$out/share/agent-models/${am.name}"
    '';

  # A model evaluation could not place: the build reads its format,
  # and refuses it with the evaluation's message.
  checkModelFormat = m:
    let
      am = modelOf m;
      formats = lib.concatStringsSep " " gatewayInfo.formats;
      loads = "gateway '${gatewayName}' loads ${
        lib.concatStringsSep ", " gatewayInfo.formats}";
    in
    ''
      fmt=$(jq -r '.format // ""' "$out/share/agent-models/${am.name}/model.json")
      case " ${formats} " in
        *" $fmt "*) ;;
        *)
          if [ -n "$fmt" ]; then is="is $fmt"; else is="has no format"; fi
          {
            echo "mkAgentStack: stack '${name}' carries models gateway"
            echo "'${gatewayName}' cannot serve:"
            echo "  model '${am.name}' $is, and ${loads}"
          } >&2
          exit 1
          ;;
      esac
    '';

  # bin/<name>-gateway: the gateway's serve over this stack's models.
  # Further arguments (--listen, more models directories, -- and the
  # server's own) pass through.
  gatewayText = ''
    #!${runtimeShell}
    set -eu
    exec ${lib.escapeShellArg gatewayBin} serve \
      "${builtins.placeholder "out"}/share/agent-models" "$@"
  '';

  hasModelsDir = checkedModels != [ ] || checkedGateway != null;

  pluginOf = p:
    p.passthru.agentPlugin or (throw ''
      mkAgentStack: '${p.pname or p.name or "<unnamed>"}' is not an agent
      plugin. Every entry in `plugins` must come from buildAgentPlugin.
    '');

  pluginNames = map (p: (pluginOf p).name) plugins;

  duplicates = lib.unique
    (lib.filter (n: lib.count (m: m == n) pluginNames > 1) pluginNames);

  checkedPlugins =
    if duplicates == [ ] then plugins
    else throw ''
      mkAgentStack: duplicate plugin names: ${
        lib.concatStringsSep ", " duplicates
      }.
      Each plugin in a stack must have a unique name.
    '';

  copyPlugin = p:
    let ap = pluginOf p; in
    ''
      cp -R "${p}/${ap.path}" "$out/share/agent-plugins/${ap.name}"
    '';

  # A stack had an `audit` output and option until ADR 0021. A call
  # still passing the option is refused by name, so its author learns
  # why and what to run instead.
  removedAudit = ''
    mkAgentStack: stack '${name}' passes `audit`, which was removed
    (ADR 0021). A stack no longer builds an audit script. Audit the
    built stack with agent-stacks instead:
      agent-stacks audit ./result
    with agent-stacks 0.10.0 or later, or plugin by plugin with the
    same:
      agent-stacks audit ./result/share/agent-plugins/<name>
    Drop `audit` from the call.
  '';
in
if args ? audit then throw removedAudit else
stdenvNoCC.mkDerivation ({
  pname = "agent-stack-${name}";
  version = "0";

  dontUnpack = true;
  dontConfigure = true;
  dontBuild = true;

  # Written to a file by the builder, so no shell quoting of the
  # script body is involved.
  inherit launcherText;
  passAsFile = [ "launcherText" ];

  # A stack composes plugins; it never rewrites their content.
  # buildAgentPlugin already resolved every interpreter to an absolute
  # store path and fails the build if any executable still carries a
  # /usr/bin/env shebang, so patching here would be a no-op at best and
  # a corruption of pinned paths at worst. Plugin files are also copied
  # read-only out of the store, which patchShebangs could not write to.
  dontPatchShebangs = true;

  installPhase = ''
    runHook preInstall

    mkdir -p "$out/share/agent-plugins" "$out/bin"
    ${lib.concatMapStringsSep "\n" copyPlugin checkedPlugins}
    install -Dm755 "$launcherTextPath" "$out/bin/${name}"
  '' + lib.optionalString hasModelsDir ''
    mkdir -p "$out/share/agent-models"
    ${lib.concatMapStringsSep "\n" linkModel checkedModels}
  '' + lib.optionalString (checkedGateway != null) ''
    ${lib.concatMapStringsSep "\n" checkModelFormat buildCheckedModels}
    install -Dm755 "$gatewayTextPath" "$out/bin/${name}-gateway"
  '' + ''

    runHook postInstall
  '';

  passthru.agentStack = {
    inherit name adapter harness agentStacks;
    plugins = pluginNames;
    modelRoles = checkedModelRoles;
    modelSampling = checkedModelSampling;
    models = modelNames;
    gateway = checkedGateway;
  };

  meta = {
    description = "Agent stack ${name} (${adapter})";
    mainProgram = name;
    # A stack is the composed environment, not a plugin and not an
    # agent — ADR 0014 names the four values.
    category = "agent-stack";
    platforms = lib.platforms.all;
  };
} // lib.optionalAttrs (checkedGateway != null) {
  # A stack with a gateway also writes its gateway script to a file.
  inherit gatewayText;
  passAsFile = [ "launcherText" "gatewayText" ];
} // lib.optionalAttrs (checkedGateway != null && buildCheckedModels != [ ]) {
  nativeBuildInputs = [ jq ];
})
