{
  pkgs,
  helpers,
  ...
}: {
  cycle-windows = direction:
    helpers.mkScript {
      name = "cycle-windows-${direction}";
      runtimeInputs = [pkgs.coreutils];
      text = ''
        # Get all windows in a predictable order (by workspace ID, then coordinates)
        windows=$(${pkgs.hyprland}/bin/hyprctl clients -j | ${pkgs.jq}/bin/jq -r 'map(select(.workspace.id > 0)) | sort_by(.workspace.id, .at[1], .at[0]) | .[].address' || true)
        active=$(${pkgs.hyprland}/bin/hyprctl activewindow -j | ${pkgs.jq}/bin/jq -r '.address // empty' || true)

        if [ -z "$windows" ]; then
          exit 0
        fi

        ${
          if direction == "prev"
          then "windows=$(${pkgs.coreutils}/bin/tac <<<\"$windows\")"
          else ""
        }

        if [ -z "$active" ]; then
          # If no window is active, focus the first one
          next_window=$(head -n1 <<<"$windows")
        else
          # Find the next window in the list after the active one
          next_window=$(${pkgs.gnugrep}/bin/grep -A1 "$active" <<<"$windows" | tail -n1 || true)

          # If we are at the end or grep didn't find the active window (e.g. it was closed), wrap around
          if [ "$next_window" == "$active" ] || [ -z "$next_window" ]; then
            next_window=$(head -n1 <<<"$windows")
          fi
        fi

        if [ -n "$next_window" ]; then
          ${pkgs.hyprland}/bin/hyprctl dispatch "hl.dsp.focus({ window = 'address:$next_window' })" || true
          ${pkgs.hyprland}/bin/hyprctl dispatch 'hl.dsp.window.bring_to_top()'
        fi
      '';
    };
}
