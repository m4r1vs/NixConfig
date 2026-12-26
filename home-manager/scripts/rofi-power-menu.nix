{
  config,
  helpers,
  host,
  pkgs,
  scripts,
  systemArgs,
  ...
}: let
  exitHyprland =
    host.windowManager
    == "hyprland"
    && config.home-manager.users.${systemArgs.username}.programs.configured.hyprland.powerMenuExit;
  # Appended to existing lines, so the script is unchanged without the entry
  exitEntry = pkgs.lib.optionalString exitHyprland ''

    texts[hyprland]="restart hyprland"'';

  windowsRebootHelper = pkgs.lib.attrByPath ["configured" "limine" "windowsRebootHelper"] null config;
  rebootWindows = !host.isDarwin && windowsRebootHelper != null;
  windowsEntry = pkgs.lib.optionalString rebootWindows ''

    texts[windows]="reboot into Windows"
    labels[windows]="Windows"'';

  view =
    if rebootWindows || exitHyprland
    then "power-wide"
    else "power";
in {
  rofi-power-menu = helpers.mkScript {
    name = "rofi-power-menu";
    # loginctl and systemctl
    runtimeInputs = pkgs.lib.optional (!host.isDarwin) pkgs.systemd;
    text = ''
      # All supported choices
      ${
        if host.isDarwin
        then "all=(shutdown reboot suspend lockscreen screensaver)"
        else "all=(shutdown reboot suspend hibernate lockscreen bios${pkgs.lib.optionalString rebootWindows " windows"}${pkgs.lib.optionalString exitHyprland " hyprland"})"
      }

      # By default, show all (i.e., just copy the array)
      show=("''${all[@]}")

      # Labels are for buttons whose text is too long for them
      declare -A texts labels
      texts[lockscreen]="lock screen"
      texts[suspend]="suspend"
      ${
        if host.isDarwin
        then ''texts[screensaver]="show screensaver"''
        else ''
          texts[hibernate]="hibernate"
          texts[bios]="reboot to BIOS"
        ''
      }
      texts[reboot]="reboot"
      texts[shutdown]="shut down"

      # By default, ask for confirmation for actions that are irreversible
      confirmations=(reboot shutdown${pkgs.lib.optionalString (!host.isDarwin) " bios"}${pkgs.lib.optionalString rebootWindows " windows"}${pkgs.lib.optionalString exitHyprland " hyprland"})${windowsEntry}${exitEntry}

      function run_action {
          case "$1" in
            ${
        if host.isDarwin
        then ''
          # Locks at once, like ⌃⌘Q. Blanks the display if that private API
          # is missing or fails
          lockscreen) ${pkgs.darwin-shims}/bin/darwin-shims lock-screen || /usr/bin/pmset displaysleepnow ;;
          suspend) /usr/bin/pmset sleepnow ;;
          screensaver) /usr/bin/open -a ScreenSaverEngine ;;
          reboot) /usr/bin/osascript -e 'tell application "System Events" to restart' ;;
          shutdown) /usr/bin/osascript -e 'tell application "System Events" to shut down' ;;
        ''
        else ''
          lockscreen)
            if [ -n "''${XDG_SESSION_ID-}" ]; then
              loginctl lock-session "$XDG_SESSION_ID"
            else
              loginctl lock-session
            fi
            ;;
          suspend) systemctl suspend ;;
          hibernate) systemctl hibernate ;;
          reboot) ${scripts.graceful-run "systemctl reboot"} ;;
          bios) ${scripts.graceful-run "systemctl reboot --firmware-setup"} ;;
          ${pkgs.lib.optionalString rebootWindows ''
            windows)
              if ! err=$(/run/wrappers/bin/sudo -n ${windowsRebootHelper}/bin/set-windows-bootnext 2>&1); then
                ${scripts.nixos-notify} -u critical -t 6000 -e "Reboot into Windows" "''${err:-Failed to set UEFI BootNext for Windows}" || true
                exit 1
              fi
              ${scripts.graceful-run "systemctl reboot"}
              ;;
          ''}
          shutdown) ${scripts.graceful-run "systemctl poweroff"} ;;
          ${pkgs.lib.optionalString exitHyprland ''hyprland) ${pkgs.hyprland}/bin/hyprctl dispatch 'hl.dsp.exit()' ;;''}
        ''
      }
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
          ${helpers.rofiLayout view}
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
              ${helpers.rofiLayout "power-confirm"}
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
