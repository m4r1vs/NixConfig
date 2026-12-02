{
  pkgs,
  lib,
  helpers,
  ...
}: {
  launch-once = {
    command,
    grep,
    useHypr ? true,
    toggle ? false,
    processGrep ? null,
  }:
    assert lib.assertMsg useHypr "launch-once: useHypr = false has been removed"; let
      lockKey = builtins.substring 0 16 (builtins.hashString "sha256" grep);
    in
      helpers.mkScript {
        name = "launch-once";
        runtimeInputs =
          [
            pkgs.coreutils
            pkgs.hyprland
            pkgs.jq
            pkgs.util-linux
          ]
          ++ lib.optional (processGrep != null) pkgs.procps;
        text =
          # bash
          ''
            find_client() {
              hyprctl clients -j | jq -c --arg g ${lib.escapeShellArg grep} 'first(.[] | select(.initialClass == $g or .initialTitle == $g or .class == $g)) // empty'
            }

            CLIENT=$(find_client)
            if [ -n "$CLIENT" ]; then
              ${
              if toggle
              then ''
                ADDR=$(printf '%s\n' "$CLIENT" | jq -r '.address')
                WORKSPACE=$(printf '%s\n' "$CLIENT" | jq -r '.workspace.id')
                CURRENT_WORKSPACE=$(hyprctl monitors -j | jq -r 'first(.[] | select(.focused == true) | .activeWorkspace.id) // empty')

                if [ "$WORKSPACE" = "$CURRENT_WORKSPACE" ]; then
                  hyprctl dispatch "hl.dsp.window.move({ workspace = 'special:minimized', follow = false, window = 'address:$ADDR' })"
                else
                  hyprctl dispatch "hl.dsp.window.move({ workspace = '$CURRENT_WORKSPACE', window = 'address:$ADDR' })"
                  hyprctl dispatch "hl.dsp.focus({ window = 'address:$ADDR' })"
                fi
              ''
              else ""
            }
              exit 0
            fi

            LOCK_FILE="''${XDG_RUNTIME_DIR:-/tmp}/launch-once-${lockKey}.lock"
            exec 9>"$LOCK_FILE"
            flock -n 9 || exit 0

            CLIENT=$(find_client)
            if [ -n "$CLIENT" ]; then
              exit 0
            fi
            ${lib.optionalString (processGrep != null) ''
              if pgrep -f -- ${lib.escapeShellArg processGrep} >/dev/null 2>&1; then
                exit 0
              fi
            ''}
            { ${command}; } 9>&- &

            # Hold the startup lock briefly until the window maps so rapid double-taps
            # cannot race past hyprctl clients before the surface appears.
            tries=0
            while [ "$tries" -lt 15 ]; do
              sleep 0.1
              if [ -n "$(find_client || true)" ]; then
                break
              fi
              tries=$((tries + 1))
            done
          '';
      };
}
