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
    icons[hyprland]="\Uf0343"
    actions[hyprland]="${pkgs.hyprland}/bin/hyprctl dispatch hl.dsp.exit()"'';
in {
  rofi-power-menu = helpers.mkScript {
    name = "rofi-power-menu";
    # loginctl and systemctl
    runtimeInputs = pkgs.lib.optional (!host.isDarwin) pkgs.systemd;
    # print_selection runs its own output on purpose. On darwin the reboot and
    # shutdown actions hold quotes that word splitting passes on literally
    # (SC2089/SC2090), so osascript gets a broken script; kept as it was.
    excludeShellChecks = ["SC2091"] ++ pkgs.lib.optionals host.isDarwin ["SC2089" "SC2090"];
    text = ''
      # All supported choices
      all=(shutdown reboot suspend hibernate lockscreen${pkgs.lib.optionalString exitHyprland " hyprland"})

      # By default, show all (i.e., just copy the array)
      show=("''${all[@]}")

      declare -A texts
      texts[lockscreen]="lock screen"
      texts[suspend]="suspend"
      texts[hibernate]="hibernate"
      texts[reboot]="reboot"
      texts[shutdown]="shut down"

      declare -A icons
      icons[lockscreen]="\Uf033e"
      icons[suspend]="\Uf04b2"
      icons[hibernate]="\Uf02ca"
      icons[reboot]="\Uf0709"
      icons[shutdown]="\Uf0425"
      icons[cancel]="\Uf0156"

      declare -A actions
      ${
        if host.isDarwin
        then ''
          actions[lockscreen]="/usr/bin/pmset displaysleepnow"
          actions[suspend]="/usr/bin/pmset sleepnow"
          actions[hibernate]="/usr/bin/pmset sleepnow"
          actions[reboot]="/usr/bin/osascript -e 'tell app \"System Events\" to restart'"
          actions[shutdown]="/usr/bin/osascript -e 'tell app \"System Events\" to shut down'"
        ''
        else ''
          actions[lockscreen]="loginctl lock-session ''${XDG_SESSION_ID-}"
          actions[suspend]="systemctl suspend"
          actions[hibernate]="systemctl hibernate"
          actions[reboot]="${scripts.graceful-run "systemctl reboot"}"
          actions[shutdown]="${scripts.graceful-run "systemctl poweroff"}"
        ''
      }

      # By default, ask for confirmation for actions that are irreversible
      confirmations=(reboot shutdown${pkgs.lib.optionalString exitHyprland " hyprland"})${exitEntry}

      function write_message {
          icon="<span font_size=\"medium\">$1</span>"
          text="<span font_size=\"medium\">$2</span>"
          echo -n "\u200e$icon \u2068$text\u2069"
      }

      function print_selection {
          echo -e "$1" | $(read -r -d ''' entry; echo "echo $entry")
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
                  ''${actions[$entry]}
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
