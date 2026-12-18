# impeccable-engine — the Rust binary every impeccable skill verb runs.
#
# Built from the commit agent-plugin-impeccable pins, read from its
# call file, so the hourly replay moves the plugin and its engine
# together. The plugin ships it in the slot upstream's launcher tries
# before downloading one (ADR 0025).
{
  lib,
  stdenv,
  rustPlatform,
  git,
}:

let
  # The plugin's call file, and its source fetched at evaluation, not as
  # a derivation, so Cargo.lock and Cargo.toml can be read without
  # import-from-derivation and no vendor hash has to be kept in step by
  # hand.
  plugin = import ../../lib/plugin-source.nix ../agent-plugin-impeccable;
  source = plugin.call;
  inherit (plugin) src;

  # What the launcher expects, against what this commit builds.
  skillVersion = lib.trim (builtins.readFile "${src}/${source.skills.impeccable}/scripts/VERSION");
  workspace = builtins.fromTOML (builtins.readFile "${src}/Cargo.toml");
in
rustPlatform.buildRustPackage {
  pname = "impeccable-engine";
  version = workspace.workspace.package.version;
  inherit src;

  cargoLock.lockFile = "${src}/Cargo.lock";
  cargoBuildFlags = [ "-p" "impeccable" ];
  # The crate's unit tests, which all live in its library; upstream
  # marks the ones that need Chromium #[ignore]. The suites under
  # crates/cli/tests drive Chrome and timed loopback servers, which
  # fail in the build sandbox.
  cargoTestFlags = [ "-p" "impeccable" "--lib" ];
  # The listing-scan tests build a git checkout and run git ls-files.
  nativeCheckInputs = [ git ];
  # Some unit tests listen on 127.0.0.1.
  __darwinAllowLocalNetworking = true;
  # The macOS Loop-install tests start a fake Loop and list processes
  # with /bin/ps, which the darwin build sandbox refuses ("Operation not
  # permitted"). The designer removal-and-apply test waits for a reply
  # that never comes in the darwin sandbox and fails after 60 seconds;
  # it passes on Linux.
  #
  # The stale-PATH-binary tests plant fake engines under the build dir,
  # but the engine runs a PATH binary only when every directory above it
  # is owned by the user or root. In the linux sandbox / is owned by the
  # overflow uid 65534, so the fakes are never probed and both tests find
  # nothing.
  checkFlags =
    lib.optionals stdenv.hostPlatform.isDarwin [
      "--skip=loop_install::tests::mac::"
      "--skip=designer::imp::tests::a_removal_and_an_apply_reach_the_agent_and_their_applied_reaches_loop"
    ]
    ++ lib.optionals stdenv.hostPlatform.isLinux [
      "--skip=engine_cleanup::tests::finds_stale_path_binaries_safely_and_skips_current_newer_relative_and_hanging"
      "--skip=engine_cleanup::tests::cached_path_probe_skips_reprobing_when_unchanged_and_invalidates_on_change"
    ];

  # The launcher execs the sibling slot without asking its version, so
  # a commit whose engine and VERSION disagree fails here instead.
  doInstallCheck = true;
  installCheckPhase = ''
    runHook preInstallCheck
    probe="$($out/bin/impeccable engine-probe)"
    if [ "$probe" != "impeccable-engine ${skillVersion}" ]; then
      echo "the skill's scripts/VERSION is ${skillVersion}, but the engine says: $probe" >&2
      exit 1
    fi
    runHook postInstallCheck
  '';

  meta = {
    description = "Engine behind the impeccable design skill's commands";
    homepage = "https://github.com/pbakaus/impeccable";
    license = lib.licenses.asl20;
    mainProgram = "impeccable";
    platforms = lib.platforms.unix;
    # Supports an agent rather than being one. ADR 0014.
    category = "agent-tool";
  };
}
