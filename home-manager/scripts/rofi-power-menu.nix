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

    texts[hyprland]="restart hyprland"
    icons[hyprland]="\Uf0343"'';

  windowsRebootHelper = pkgs.lib.attrByPath ["configured" "limine" "windowsRebootHelper"] null config;
  rebootWindows = !host.isDarwin && windowsRebootHelper != null;
  windowsEntry = pkgs.lib.optionalString rebootWindows ''

    texts[windows]="reboot into Windows"
    icons[windows]="\Uf05b3"'';

  # Locks the macOS session at once, like ⌃⌘Q, whatever the "require password
  # after sleep" delay is. `pmset displaysleepnow` only blanks the display,
  # the CGSession binary is gone, and sending ⌃⌘Q through System Events needs
  # Accessibility for the caller (RofiDarwin runs as a launchd agent). So call
  # SACLockScreenImmediate() from the private login.framework, which is what
  # ⌃⌘Q itself uses and needs no privacy permission. The framework only lives
  # in the dyld shared cache and the SDK has no stub for it, so it is resolved
  # with dlopen/dlsym at runtime; `--check` resolves without locking.
  lockScreen = pkgs.runCommandCC "sac-lock-screen" {} ''
    mkdir -p $out/bin
    cat >lock.c <<'EOF'
    #include <dlfcn.h>
    #include <stdio.h>
    #include <string.h>

    int main(int argc, char **argv) {
      void *login = dlopen("/System/Library/PrivateFrameworks/login.framework/Versions/Current/login", RTLD_LAZY);
      if (!login) {
        fprintf(stderr, "sac-lock-screen: %s\n", dlerror());
        return 1;
      }
      int (*lock)(void) = (int (*)(void))dlsym(login, "SACLockScreenImmediate");
      if (!lock) {
        fprintf(stderr, "sac-lock-screen: %s\n", dlerror());
        return 1;
      }
      if (argc > 1 && strcmp(argv[1], "--check") == 0) return 0;
      return lock() == 0 ? 0 : 1;
    }
    EOF
    $CC -O2 -Wall -Werror -o $out/bin/sac-lock-screen lock.c
  '';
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

      declare -A texts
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

      declare -A icons
      icons[lockscreen]="\Uf033e"
      icons[suspend]="\Uf04b2"
      ${
        if host.isDarwin
        then ''icons[screensaver]="\Uf0379"''
        else ''
          icons[hibernate]="\Uf02ca"
          icons[bios]="\Uf035b"
        ''
      }
      icons[reboot]="\Uf0709"
      icons[shutdown]="\Uf0425"
      icons[cancel]="\Uf0156"

      # By default, ask for confirmation for actions that are irreversible
      confirmations=(reboot shutdown${pkgs.lib.optionalString (!host.isDarwin) " bios"}${pkgs.lib.optionalString rebootWindows " windows"}${pkgs.lib.optionalString exitHyprland " hyprland"})${windowsEntry}${exitEntry}

      function run_action {
          case "$1" in
            ${
        if host.isDarwin
        then ''
          # Blank the display if the private API is missing or fails
          lockscreen) ${lockScreen}/bin/sac-lock-screen || /usr/bin/pmset displaysleepnow ;;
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

      function write_message {
          icon="<span font_size=\"medium\">$1</span>"
          text="<span font_size=\"medium\">$2</span>"
          echo -n "\u200e$icon \u2068$text\u2069"
      }

      function print_selection {
          printf '%b\n' "$1"
      }

      declare -A messages
      declare -A confirmationMessages
      for entry in "''${all[@]}"
      do
          messages[$entry]=$(write_message "''${icons[$entry]}" "''${texts[$entry]^}")
      done
      for entry in "''${all[@]}"
      do
          # Add zero-width space character (\u200b) to icon to ensure confirmation-
          # and regular messages never collide.
          confirmationMessages[$entry]=$(write_message "''${icons[$entry]}\u200b" "Yes, ''${texts[$entry]}")
      done
      confirmationMessages[cancel]=$(write_message "''${icons[cancel]}" "No, cancel")

      # Rofi calls the script again with the chosen entry as the argument
      if [ $# -gt 0 ]
      then
          selection="$*"
      fi

      # Don't allow custom entries
      echo -e "\0no-custom\x1ftrue"
      # Use markup
      echo -e "\0markup-rows\x1ftrue"

      if [ -z "''${selection+x}" ]
      then
          echo -e "\0prompt\x1fPower menu"
          for entry in "''${show[@]}"
          do
              echo -e "''${messages[$entry]}\0icon\x1f''${icons[$entry]}"
          done
      else
          for entry in "''${show[@]}"
          do
              if [ "$selection" = "$(print_selection "''${messages[$entry]}")" ]
              then
                  # Check if the selected entry is listed in confirmation requirements
                  for confirmation in "''${confirmations[@]}"
                  do
                      if [ "$entry" = "$confirmation" ]
                      then
                          # Ask for confirmation
                          echo -e "\0prompt\x1fAre you sure"
                          echo -e "''${confirmationMessages[$entry]}\0icon\x1f''${icons[$entry]}"
                          echo -e "''${confirmationMessages[cancel]}\0icon\x1f''${icons[cancel]}"
                          exit 0
                      fi
                  done
                  # If not, then no confirmation is required, so mark confirmed
                  selection=$(print_selection "''${confirmationMessages[$entry]}")
              fi
              if [ "$selection" = "$(print_selection "''${confirmationMessages[$entry]}")" ]
              then
                  # Perform the action
                  run_action "$entry"
                  exit 0
              fi
              if [ "$selection" = "$(print_selection "''${confirmationMessages[cancel]}")" ]
              then
                  # Do nothing
                  exit 0
              fi
          done
          # The selection didn't match anything, so raise an error
          echo "Invalid selection: $selection" >&2
          exit 1
      fi
    '';
  };
}
