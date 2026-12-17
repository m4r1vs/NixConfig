{
  pkgs,
  lib,
  host,
  ...
}:
lib.optionalAttrs host.isDarwin {
  /*
  macOS counterpart of `hyprpicker -a`: opens the system color loupe
  (NSColorSampler), copies the clicked color as #rrggbb and exits; Escape
  cancels. Built with the system Swift toolchain like RofiDarwin, since the
  Nix stdenv's SDK variables would point swiftc at the wrong standard library.
  */
  pick-color = pkgs.runCommand "pick-color" {} ''
    env -u LD -u CC -u CXX -u DEVELOPER_DIR -u SDKROOT -u NIX_LDFLAGS -u NIX_CFLAGS_COMPILE \
      HOME="$TMPDIR" PATH="/usr/bin:/usr/sbin:/bin:/sbin:$PATH" \
      /usr/bin/xcrun swiftc -O -disable-sandbox ${./pick-color/main.swift} -o "$out"
  '';
}
