{
  lib,
  stdenvNoCC,
  fetchurl,
}:
# TODO: add PR to add to nixpkgs
stdenvNoCC.mkDerivation (finalAttrs: {
  pname = "skhd-zig";
  version = "0.2.4";

  src = fetchurl {
    url = "https://github.com/jackielii/skhd.zig/releases/download/v${finalAttrs.version}/skhd-arm64-macos.tar.gz";
    hash = "sha256-lL9zNnfSlp0+7c9BYSyhhWgGDj+ToB9T5GoHmja86/0=";
  };

  sourceRoot = ".";

  # Upstream signs skhd.app (bundle id com.jackielii.skhd), and macOS keys
  # the Accessibility grant to that signature; stripping or patching would
  # invalidate it.
  dontFixup = true;

  installPhase = ''
    runHook preInstall
    mkdir -p "$out/Applications" "$out/bin"
    cp -R skhd.app "$out/Applications/"
    ln -s ../Applications/skhd.app/Contents/MacOS/skhd "$out/bin/skhd"
    runHook postInstall
  '';

  meta = {
    description = "skhd-compatible hotkey daemon for macOS in Zig, with device-aware remapping, hotkey sequences and aliases";
    homepage = "https://github.com/jackielii/skhd.zig";
    platforms = ["aarch64-darwin"];
    sourceProvenance = [lib.sourceTypes.binaryNativeCode];
    mainProgram = "skhd";
  };
})
