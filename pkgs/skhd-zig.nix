{
  lib,
  stdenv,
  fetchurl,
}:
# TODO: add PR to add to nixpkgs
stdenv.mkDerivation (finalAttrs: {
  pname = "skhd-zig";
  version = "0.0.17";

  src = fetchurl {
    url = "https://github.com/jackielii/skhd.zig/releases/download/v${finalAttrs.version}/skhd-arm64-macos.tar.gz";
    hash = "sha256-1lvvQoUOCxpus07L5KsG1l30GI+LP+KkvLGQN12KFhs=";
  };

  sourceRoot = ".";

  installPhase = ''
    runHook preInstall
    mkdir -p "$out/bin"
    cp ./skhd-arm64-macos "$out/bin/skhd"
    runHook postInstall
  '';

  meta = {
    description = "Simple hotkey daemon for macOS rewritten in Zig";
    homepage = "https://github.com/jackielii/skhd.zig";
    platforms = lib.platforms.darwin;
    mainProgram = "skhd";
  };
})
