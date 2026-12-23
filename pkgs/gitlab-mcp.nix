{
  lib,
  buildNpmPackage,
  importNpmLock,
  nodejs_22,
  src,
}: let
  packageJson = lib.importJSON "${src}/package.json";
in
  buildNpmPackage {
    pname = "gitlab-mcp";
    inherit (packageJson) version;
    inherit src;

    nodejs = nodejs_22;

    # Upstream's flake ships an unmaintained npmDepsHash that breaks on every
    # package-lock.json bump. Derive per-package fetches directly from
    # package-lock.json integrity hashes instead.
    npmDeps = importNpmLock {
      npmRoot = src;
    };
    inherit (importNpmLock) npmConfigHook;

    meta = {
      inherit (packageJson) description;
      homepage = "https://github.com/zereight/gitlab-mcp";
      license = lib.licenses.mit;
      mainProgram = "zereight-mcp-gitlab";
    };
  }
