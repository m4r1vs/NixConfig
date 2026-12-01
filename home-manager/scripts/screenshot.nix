{
  pkgs,
  scripts,
  helpers,
  host,
  lib,
  config,
  systemArgs,
  ...
}: let
  hasHeyComputer =
    (!host.isDarwin)
    && (config.home-manager.users.${systemArgs.username}.programs.configured.hey-computer.enable or false);
in {
  screenshot =
    pkgs.writeShellScript "screenshot"
    ''
      set -uo pipefail

      # Kept after the script exits (GIMP / "Copy Path" / "Ask Computer" actions), so no file cleanup trap
      SHOT_DIR="''${XDG_RUNTIME_DIR:-/tmp}/screenshots"
      mkdir -p -m 700 "$SHOT_DIR"
      SHOT_NAME="screenshot_$(date +%Y-%m-%d-%H-%M-%S).png"
      OUTPUT="$SHOT_DIR/$SHOT_NAME"

      FREEZE_PID=""
      cleanup_freeze() {
        if [ -n "$FREEZE_PID" ]; then
          kill "$FREEZE_PID" 2>/dev/null || true
          wait "$FREEZE_PID" 2>/dev/null || true
          FREEZE_PID=""
        fi
      }
      trap cleanup_freeze EXIT

      # Freeze and capture synchronously instead of hyprshot, which backgrounds
      # grim and exits as soon as slurp closes (racing against 5K PNG writes).
      ${pkgs.hyprpicker}/bin/hyprpicker -r -z -q >/dev/null 2>&1 &
      FREEZE_PID=$!
      sleep 0.15

      if ! GEOM="$(${pkgs.slurp}/bin/slurp -d 2>/dev/null)" || [ -z "$GEOM" ]; then
        cleanup_freeze
        ${scripts.nixos-notify} -u low -e -h string:synchronous:screenshot-cancelled "Screenshot Cancelled"
        exit 0
      fi

      if ! ${pkgs.grim}/bin/grim -g "$GEOM" "$OUTPUT"; then
        cleanup_freeze
        exit 1
      fi
      cleanup_freeze

      ${pkgs.wl-clipboard}/bin/wl-copy --type image/png < "$OUTPUT"
      ${helpers.playSound "screenshot"}

      FINAL_DESTINATION="$SHOT_DIR"

      if [[ "''${1-}" == *"edit"* ]]; then
        mkdir -p "$HOME/Pictures/Screenshots"
        EDITED="$HOME/Pictures/Screenshots/$SHOT_NAME"

        ${pkgs.swappy}/bin/swappy -f "$OUTPUT" -o "$EDITED"
        if [ -f "$EDITED" ]; then
          ${pkgs.wl-clipboard}/bin/wl-copy --type image/png < "$EDITED"
          rm -f "$OUTPUT"
        else
          mv "$OUTPUT" "$EDITED"
        fi
        OUTPUT="$EDITED"
        FINAL_DESTINATION="~/Pictures/Screenshots"
      fi

      [ -s "$OUTPUT" ] || exit 0

      RESPONSE="$(${scripts.nixos-notify} -u low -e -t 8000 -i "$OUTPUT" ${lib.optionalString hasHeyComputer ''--action="ask=Ask Computer" ''}--action="gimp=Open in Gimp" --action="path=Copy Path" "Copied and saved to $FINAL_DESTINATION" || true)"

      ${lib.optionalString hasHeyComputer ''
        if [[ "$RESPONSE" == "ask" ]]; then
          HEY_COMPUTER_ATTACH_IMAGE="''${OUTPUT}"$'\n' \
            HEY_COMPUTER_PROMPT_PREFIX="Ask Computer about screenshot..." \
            ${scripts.rofi-launch} ask &
        fi
      ''}

      if [[ "$RESPONSE" == *"gimp"* ]]; then
        ${pkgs.gimp}/bin/gimp "$OUTPUT" &
      fi

      if [[ "$RESPONSE" == *"path"* ]]; then
        echo "$OUTPUT" | ${helpers.clipboard.copy}
        ${helpers.playSound "clipboard"}
      fi
    '';
}
