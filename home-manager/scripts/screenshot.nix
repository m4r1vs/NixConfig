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
  hcCopy = helpers.heyComputerCopy;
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
      ${pkgs.findutils}/bin/find "$SHOT_DIR" -maxdepth 1 -type f -name 'screenshot_*.png' -mmin +60 -delete 2>/dev/null || true
      SHOT_NAME="screenshot_$(date +%Y-%m-%d-%H-%M-%S).png"
      OUTPUT="$SHOT_DIR/$SHOT_NAME"

      ${helpers.captureRegion}
      trap cleanup_freeze EXIT

      capture_region "$OUTPUT" || case $? in
        1)
          ${scripts.nixos-notify} -u low -n nix-mascot-confused -e -h string:synchronous:screenshot-cancelled "Screenshot Cancelled"
          exit 0
          ;;
        *) exit 1 ;;
      esac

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

      RESPONSE="$(${scripts.nixos-notify} -u low -e -t 8000 -i "$OUTPUT" ${lib.optionalString hasHeyComputer ''--action="ask=${hcCopy.ask}" ''}--action="gimp=Open in Gimp" --action="path=Copy Path" "Copied and saved to $FINAL_DESTINATION" || true)"

      ${lib.optionalString hasHeyComputer ''
        if [[ "$RESPONSE" == "ask" ]]; then
          HEY_COMPUTER_ATTACH_IMAGE="''${OUTPUT}"$'\n' \
            HEY_COMPUTER_PROMPT_PREFIX="${hcCopy.ask} about screenshot…" \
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
