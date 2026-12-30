{
  helpers,
  host,
  lib,
  pkgs,
  ...
}:
# Only macOS. Linux has it in wayland-shell
lib.optionalAttrs host.isDarwin {
  rofi-power-menu = helpers.mkScript {
    name = "rofi-power-menu";
    text = ''
      # All supported choices
      all=(shutdown reboot suspend lockscreen screensaver)

      # By default, show all (i.e., just copy the array)
      show=("''${all[@]}")

      # Labels are for buttons whose text is too long for them
      declare -A texts labels
      texts[lockscreen]="lock screen"
      texts[suspend]="suspend"
      texts[screensaver]="show screensaver"
      texts[reboot]="reboot"
      texts[shutdown]="shut down"

      # By default, ask for confirmation for actions that are irreversible
      confirmations=(reboot shutdown)

      function run_action {
          case "$1" in
            # Locks at once, like ⌃⌘Q. Blanks the display if that private API
            # is missing or fails
            lockscreen) ${pkgs.darwin-shims}/bin/darwin-shims lock-screen || /usr/bin/pmset displaysleepnow ;;
            suspend) /usr/bin/pmset sleepnow ;;
            screensaver) /usr/bin/open -a ScreenSaverEngine ;;
            reboot) /usr/bin/osascript -e 'tell application "System Events" to restart' ;;
            shutdown) /usr/bin/osascript -e 'tell application "System Events" to shut down' ;;
            *)
              echo "Unknown action: $1" >&2
              exit 1
              ;;
          esac
      }

      ${helpers.rofiRows}

      # Only with rows: DarwinShims stays open if there is any output
      menu() {
        printf '\000no-custom\037true\n'
        printf '\000prompt\037%s\n' "$1"
      }

      # The chosen entry, or nothing at first
      selection="''${ROFI_INFO:-}"
      case "$selection" in
        "")
          menu "Power menu"
          for entry in "''${show[@]}"; do
            # Green is what keeps the session
            case "$entry" in
              suspend | hibernate | lockscreen) keeps=true ;;
              *) keeps=false ;;
            esac
            rofi_row "$entry" "''${labels[$entry]:-''${texts[$entry]^}}" "" info "$entry" active "$keeps" meta "''${texts[$entry]}"
          done
          exit 0
          ;;
        cancel) exit 0 ;;
        yes:*) run_action "''${selection#yes:}" ;;
        *)
          for entry in "''${confirmations[@]}"; do
            if [ "$entry" = "$selection" ]; then
              menu "Are you sure"
              rofi_row "$entry" "Yes, ''${texts[$entry]}" "" info "yes:$entry"
              rofi_row cancel "No, cancel" "" info cancel active true
              exit 0
            fi
          done
          run_action "$selection"
          ;;
      esac
    '';
  };
}
