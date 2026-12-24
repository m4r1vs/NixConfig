{
  lib,
  buildNpmPackage,
  fetchFromGitHub,
  makeWrapper,
  nodejs_22,
  python3,
}:
# Headless client of Self-hosted LiveSync. Bump it together with the plugin in
# Obsidian, see nixos-modules/server/docs/LIVESYNC.md
buildNpmPackage (finalAttrs: {
  pname = "livesync-cli";
  version = "1.0.58";

  src = fetchFromGitHub {
    owner = "vrtmrz";
    repo = "obsidian-livesync";
    tag = finalAttrs.version;
    hash = "sha256-5z+z7xoTcAqFghW8dQMP4GsRpWiTmZCkTXGbLZ77nPI=";
  };

  nodejs = nodejs_22;
  npmDepsHash = "sha256-Qc+WovahKYdaL9P6iQAmXe3r+IXyex90oqN1RRxoyEE=";

  # leveldown compiles its native binding with node-gyp
  nativeBuildInputs = [
    makeWrapper
    python3
  ];
  env.npm_config_build_from_source = "true";

  npmBuildScript = "build";
  npmWorkspace = "src/apps/cli";

  disallowedReferences = [python3];

  # The bundle loads PouchDB, chokidar and others from node_modules at runtime
  installPhase = ''
    runHook preInstall

    npm prune --omit=dev --ignore-scripts --no-audit --no-fund
    # Links to the workspaces, which are not installed
    find node_modules -type l ! -path '*/.bin/*' -lname '*src/apps/*' -delete

    # Of leveldown only the binding built here is needed. The rest (prebuilt
    # ones for other systems, build files) would pull python and the npm cache
    # into the closure.
    find node_modules -type d -name leveldown -prune -print0 | while IFS= read -r -d "" dir; do
      if [ -d "$dir/build" ]; then
        mv "$dir/build/Release/leveldown.node" leveldown.node.tmp
        rm -rf "$dir/build" "$dir/prebuilds" "$dir/deps"
        mkdir -p "$dir/build/Release"
        mv leveldown.node.tmp "$dir/build/Release/leveldown.node"
      fi
    done

    root="$out/lib/livesync-cli"
    mkdir -p "$root/src/apps/cli" "$out/bin"
    cp -r node_modules "$root/"
    cp -r src/apps/cli/dist src/apps/cli/package.json "$root/src/apps/cli/"
    if [ -d src/apps/cli/node_modules ]; then
      cp -r src/apps/cli/node_modules "$root/src/apps/cli/"
    fi
    makeWrapper ${lib.getExe nodejs_22} "$out/bin/livesync-cli" \
      --add-flags "$root/src/apps/cli/dist/index.cjs"

    runHook postInstall
  '';

  # Upstream's installer once shipped an incomplete bundle, so load all of it
  doInstallCheck = true;
  installCheckPhase = ''
    runHook preInstallCheck
    "$out/bin/livesync-cli" --help | grep -q daemon
    HOME="$TMPDIR" "$out/bin/livesync-cli" init-settings "$TMPDIR/settings.json"
    test -s "$TMPDIR/settings.json"
    # Opens the LevelDB database
    mkdir "$TMPDIR/db"
    echo hello | "$out/bin/livesync-cli" "$TMPDIR/db" --settings "$TMPDIR/settings.json" put note.md
    "$out/bin/livesync-cli" "$TMPDIR/db" --settings "$TMPDIR/settings.json" cat note.md | grep -q hello
    runHook postInstallCheck
  '';

  meta = {
    description = "Headless client for Self-hosted LiveSync, syncs an Obsidian vault with CouchDB";
    homepage = "https://github.com/vrtmrz/obsidian-livesync/tree/main/src/apps/cli";
    license = lib.licenses.mit;
    mainProgram = "livesync-cli";
    platforms = lib.platforms.unix;
  };
})
