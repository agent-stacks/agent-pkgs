# NVIDIA SkillSpector, the security scanner `agent-stacks audit` runs.
# Packaged for the CI job that audits every plugin in this set and for
# users, as `agent-stacks/skillspector` in the catalog. ADR 0020.
#
# Built with uv2nix from the uv.lock upstream ships at the release tag
# source.json pins, by revision and NAR hash. The tree is fetched at
# evaluation, not as a derivation, so uv2nix reads its uv.lock without
# import-from-derivation, as lib/plugin-source.nix fetches a plugin's
# (ADR 0025). The version is that tag's. update.sh moves source.json to
# a new release, in a reviewed pull request update-pkgs.yml opens; it
# was the `skillspector-src` flake input until 2026-12-11 (ADR 0020,
# amended). Ported from flox/floxenvs .flox/pkgs/skillspector, with
# that repository's vendored lock and sibling wrapper packages for the
# uv2nix libraries replaced by this flake's inputs.
#
# python313 and yara (the libyara yara-python builds against) are not
# pinned here: they come from this flake's nixpkgs and move with its
# hourly bump. A known limit, ADR 0020.
#
# The python it runs on is python313 without what only building against
# or developing CPython needs: config-* (libpython*.a, python-config),
# idlelib, tkinter and the test suite. On darwin the static libpython's
# debug info names the compiler, the SDK and LLVM in a form nixpkgs'
# nuke-refs does not catch, so stock python313 holds about 1.2 GiB of
# toolchain alive; this python's closure has none of it. Linux gets the
# same python, so both systems run what was tested. The cost is that
# CI builds this python itself rather than fetching it from the
# binary cache.
{
  lib,
  python313,
  callPackage,
  yara,
  runCommand,
  makeBinaryWrapper,
  pyproject-nix,
  uv2nix,
  pyproject-build-systems,
}:

let
  source = lib.importJSON ./source.json;

  # The NAR hash of the unpacked tree, which is what fetchTarball's
  # sha256 checks; the same hash a github flake input records.
  skillspector-src = builtins.fetchTarball {
    url = "https://github.com/${source.owner}/${source.repo}/archive/${source.rev}.tar.gz";
    sha256 = source.narHash;
  };

  python = python313.override {
    stripConfig = true;
    stripIdlelib = true;
    stripTkinter = true;
    stripTests = true;
  };

  workspace = uv2nix.lib.workspace.loadWorkspace {
    workspaceRoot = skillspector-src;
  };

  overlay = workspace.mkPyprojectOverlay {
    sourcePreference = "wheel";
  };

  pyprojectOverrides =
    final: prev:
    let
      addBuildSystem =
        buildSystem: pkg:
        pkg.overrideAttrs (old: {
          nativeBuildInputs =
            (old.nativeBuildInputs or [ ]) ++ final.resolveBuildSystem { "${buildSystem}" = [ ]; };
        });
      addSetuptools = addBuildSystem "setuptools";
    in
    {
      # forbiddenfruit sdist needs setuptools (no build-system decl).
      forbiddenfruit = addSetuptools prev.forbiddenfruit;

      # yara-python sdist needs setuptools + the libyara
      # C library at build time.
      yara-python = (addSetuptools prev.yara-python).overrideAttrs (old: {
        buildInputs = (old.buildInputs or [ ]) ++ [ yara ];
      });
    };

  pythonSet =
    (callPackage pyproject-nix.build.packages {
      inherit python;
    }).overrideScope
      (
        lib.composeManyExtensions [
          pyproject-build-systems.overlays.default
          overlay
          pyprojectOverrides
        ]
      );

  venv = pythonSet.mkVirtualEnv "skillspector-env" workspace.deps.default;

  # The workspace root is skillspector itself, so its version is the
  # one the tag's pyproject.toml declares.
  version = pythonSet.skillspector.version;

in
# Expose ONLY bin/skillspector. Installing the venv itself would put its
# bin/python{,3,3.13} symlinks on the environment's bin/ and collide
# with an environment-level python3.
runCommand "skillspector-${version}"
  {
    pname = "skillspector";
    inherit version;
    nativeBuildInputs = [ makeBinaryWrapper ];

    passthru = {
      inherit venv python;
    };

    meta = {
      description = "Security scanner for AI agent skills";
      homepage = "https://github.com/NVIDIA/SkillSpector";
      license = lib.licenses.asl20;
      mainProgram = "skillspector";
      platforms = [
        "aarch64-darwin"
        "aarch64-linux"
        "x86_64-linux"
      ];
      # Audits plugins rather than being an agent or one. ADR 0014.
      category = "agent-tool";
    };
  }
  ''
    mkdir -p $out/bin
    makeBinaryWrapper ${venv}/bin/skillspector $out/bin/skillspector
  ''
