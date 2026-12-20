{
  lib,
  buildNpmPackage,
  fetchurl,
  nodejs_22,
  python3,
  pkg-config,
}:
buildNpmPackage rec {
  pname = "obsidian-headless";
  version = "0.0.14";

  src = fetchurl {
    url = "https://registry.npmjs.org/obsidian-headless/-/obsidian-headless-${version}.tgz";
    hash = "sha256-73UpjtOjVtyypN6Yxu/hCyrGSwBVYAcRi2rHBTXnMVY=";
  };

  sourceRoot = "package";

  postPatch = ''
    cp ${./package-lock.json} package-lock.json
  '';

  nodejs = nodejs_22;
  npmDepsHash = "sha256-/KkujSnrGTikkGV5jukRRtNOV/QK5J9FxAL1CesDOak=";
  dontNpmBuild = true;
  npmFlags = ["--ignore-scripts"];

  nativeBuildInputs = [
    python3
    pkg-config
  ];

  # better-sqlite3 ships native bindings compiled via node-gyp during rebuild.
  postBuild = ''
    npm_config_build_from_source=true npm rebuild better-sqlite3
  '';

  meta = {
    description = "Official headless CLI client for Obsidian Sync and Publish";
    homepage = "https://github.com/obsidianmd/obsidian-headless";
    license = lib.licenses.unfree;
    mainProgram = "ob";
    platforms = lib.platforms.linux;
  };
}
