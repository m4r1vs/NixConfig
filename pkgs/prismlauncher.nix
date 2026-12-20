{
  lib,
  prismlauncher,
  isDarwin,
}:
# On Darwin, wrapQtAppsHook walks the entire PrismLauncher.app bundle, wrapping
# bundled dylibs/frameworks and crashing bash on framework directory symlinks.
# Only wrap the launcher binary and expose bin/prismlauncher (NixOS/nixpkgs#591731).
if isDarwin
then
  prismlauncher.overrideAttrs (oldAttrs:
    lib.optionalAttrs (lib.hasInfix "wrapQtAppsHook" (oldAttrs.buildCommand or "")) {
      dontWrapQtApps = true;
      buildCommand =
        lib.replaceStrings ["wrapQtAppsHook"] [
          ''
            wrapQtApp "$out/Applications/PrismLauncher.app/Contents/MacOS/prismlauncher"
            mkdir -p "$out/bin"
            ln -s "$out/Applications/PrismLauncher.app/Contents/MacOS/prismlauncher" "$out/bin/prismlauncher"
          ''
        ]
        oldAttrs.buildCommand;
    })
else prismlauncher
