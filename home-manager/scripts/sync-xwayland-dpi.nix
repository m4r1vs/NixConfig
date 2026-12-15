/*
Syncs XWayland's Xft.dpi resource (`xrdb -merge`) from the active Hyprland
monitors' scale. With `xwayland.force_zero_scaling = true`, XWayland exposes
native physical pixels (so apps stay sharp and games run at full resolution),
which means X11/SDL3/CEF clients like Steam rely on `Xft.dpi` (96 * scale) to
scale their UI to match Hyprland's display scale.
*/
{
  pkgs,
  helpers,
  ...
}: {
  sync-xwayland-dpi = helpers.mkScript {
    name = "sync-xwayland-dpi";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.hyprland
      pkgs.jq
      pkgs.xrdb
    ];
    text =
      # bash
      ''
        ${helpers.hyprEnv}

        ensure_hypr_env

        if [ -z "''${DISPLAY:-}" ]; then
          for sock in /tmp/.X11-unix/X*; do
            [ -S "$sock" ] || continue
            export DISPLAY=":''${sock##*/X}"
            break
          done
        fi

        [ -n "''${DISPLAY:-}" ] || exit 0

        dpi=$(
          hyprctl monitors -j 2>/dev/null \
            | jq -r '
                [.[] | select((.disabled | not) and ((.scale // 0) > 0)) | .scale]
                | if length > 0 then ((max * 96) + 0.5 | floor) else empty end
              ' \
            || true
        )

        [ -n "$dpi" ] || exit 0

        if ! printf 'Xft.dpi: %s\n' "$dpi" | xrdb -merge >/dev/null 2>&1; then
          sleep 0.3
          printf 'Xft.dpi: %s\n' "$dpi" | xrdb -merge >/dev/null 2>&1 || true
        fi
      '';
  };
}
