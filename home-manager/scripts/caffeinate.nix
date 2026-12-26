{
  pkgs,
  scripts,
  helpers,
  host,
  ...
}: let
  /*
  macOS: a launchd job (hosts/darwin/modules/caffeinate.nix) runs Apple's
  caffeinate, and `pmset disablesleep` also keeps the Mac awake with the lid
  closed. The state is always read from the system, so it includes what was
  changed by hand. Never look for processes called caffeinate: Claude Code and
  terminals run their own.
  */
  darwinLib =
    # bash
    ''
      job="gui/$UID/org.nix-community.home.caffeinate"

      job_running() {
          local info
          info=$(/bin/launchctl print "$job" 2>/dev/null) || return 1
          [[ "$info" == *"state = running"* ]]
      }

      lid_sleep_disabled() {
          local settings
          settings=$(/usr/bin/pmset -g)
          [[ "$settings" =~ SleepDisabled[[:space:]]+1 ]]
      }

      # Prints off, caffeinated or coked-up
      current_state() {
          if lid_sleep_disabled; then
              echo coked-up
          elif job_running; then
              echo caffeinated
          else
              echo off
          fi
      }

      # launchctl returns before the job has started or ended
      wait_for_job() {
          local _
          for _ in {1..30}; do
              if job_running; then
                  [ "$1" = running ] && return 0
              else
                  [ "$1" = stopped ] && return 0
              fi
              sleep 0.1
          done
          return 1
      }

      start_job() {
          job_running && return 0
          /bin/launchctl kickstart "$job" >/dev/null && wait_for_job running
      }

      stop_job() {
          job_running || return 0
          /bin/launchctl kill SIGTERM "$job" && wait_for_job stopped
      }

      # The sudo rule allows exactly these two commands, with 0 and 1
      set_disablesleep() {
          /usr/bin/sudo -n /usr/bin/pmset disablesleep "$1" >/dev/null
      }

      refresh_menubar() {
          ${helpers.menubarSignal 8}
      }

      notify() {
          ${scripts.nixos-notify} -e -h string:synchronous:caffeinate-script "$@"
      }

      fail() {
          refresh_menubar
          notify -u normal -n nix-mascot-panicked -t 10000 "$1" "$2"
          exit 1
      }

      all_off() {
          if lid_sleep_disabled && ! set_disablesleep 0; then
              fail "Still coked up" "pmset could not allow sleep again"
          fi
          stop_job || fail "Still caffeinated" "The caffeinate job did not stop"
          refresh_menubar
          notify -u low -n nix-mascot-sleepy -t 3500 "Uncaffeinated" "Now I can fall asleep"
      }
    '';
in {
  caffeinate = helpers.mkScript {
    name = "caffeinate";
    runtimeInputs = [pkgs.coreutils];
    text =
      if host.isDarwin
      then
        # bash
        ''
          ${darwinLib}
          state=$(current_state)

          if [ "''${1-}" = "toggle" ]; then
              if [ "$state" = off ]; then
                  start_job || fail "Could not caffeinate" "The caffeinate job did not start"
                  refresh_menubar
                  notify -u low -n nix-mascot-caffeinated -t 3500 "Caffeinated" "No more falling asleep!!"
              else
                  all_off
              fi
              exit 0
          fi

          # Modules hide while their text is empty; `alt` picks the icon
          case "$state" in
              caffeinated)
                  echo '{"text": "󰅶", "alt": "caffeinated", "class": "active", "tooltip": "<b>Caffeinated</b>\nSleeps only when the lid is closed\n\nClick to fall asleep again"}'
                  ;;
              coked-up)
                  echo '{"text": "󰅶", "alt": "coked-up", "class": "active", "tooltip": "<b>Coked up</b>\nStays awake even with the lid closed\n\nClick to fall asleep again"}'
                  ;;
              *)
                  echo '{"text": "", "class": "inactive"}'
                  ;;
          esac
        ''
      else ''
        # Waybar's custom/caffeinate module refreshes on SIGRTMIN+8
        refresh_waybar() {
            ${helpers.waybarSignal "RTMIN+8"}
        }

        list_inhibitors() {
            ${pkgs.systemd}/bin/busctl call org.freedesktop.login1 /org/freedesktop/login1 org.freedesktop.login1.Manager ListInhibitors --json=short
        }

        if [ "''${1-}" = "toggle" ]; then
            if ${pkgs.procps}/bin/pgrep -f "systemd-inhibit --who=Nixos-Caffeinate" > /dev/null; then
                ${pkgs.procps}/bin/pkill -f "systemd-inhibit --who=Nixos-Caffeinate" || true
                # logind releases the lock asynchronously once the fd is closed
                sleep 0.1
                refresh_waybar
                ${scripts.nixos-notify} -u low -n nix-mascot-sleepy -e -t 3500 -h string:synchronous:caffeinate-script "Uncaffeinated" "Now I can fall asleep 󰒲 "
            else
                # Signal waybar from inside the inhibited command, so the lock already exists
                ${pkgs.systemd}/bin/systemd-inhibit --who=Nixos-Caffeinate --why="Caffeinate active" --what=idle:sleep:handle-lid-switch \
                    ${pkgs.bash}/bin/sh -c "${helpers.waybarSignal "RTMIN+8"}; exec ${pkgs.coreutils}/bin/sleep infinity" &
                ${scripts.nixos-notify} -u low -n nix-mascot-caffeinated -e -t 3500 -h string:synchronous:caffeinate-script "Caffeinated" "No more falling asleep!!"
            fi
        else
            # The exit status stays jq's, as it was before pipefail
            { list_inhibitors || true; } | ${pkgs.jq}/bin/jq -c '.data[0] as $i |
                if any($i[]; .[1] == "Nixos-Caffeinate") then {
                    text: "󰅶",
                    class: "active",
                    tooltip: ($i | map(select(.[3] == "block")) |
                        if length > 0 then
                            "<b>Active Inhibitors:</b>\n" + (map("• <b>\(.[1])</b> (\(.[0])): \(.[2])") | join("\n"))
                        else
                            "No active inhibitors"
                        end)
                } else {
                    text: "",
                    class: "inactive"
                } end'
        fi
      '';
  };

  # caffeinate plus `pmset disablesleep`, macOS only
  coke-up = helpers.mkScript {
    name = "coke-up";
    runtimeInputs = [pkgs.coreutils];
    text =
      if host.isDarwin
      then
        # bash
        ''
          ${darwinLib}
          if [ "''${1-}" != "toggle" ]; then
              echo "usage: coke-up toggle" >&2
              exit 2
          fi

          if [ "$(current_state)" = coked-up ]; then
              all_off
          else
              set_disablesleep 1 || fail "Could not coke up" "pmset could not disable sleep"
              start_job || fail "Only half coked up" "Sleep is off, but the display may still turn off"
              refresh_menubar
              notify -u low -n nix-mascot-turbo -t 3500 "Coked up" "Not even closing the lid stops me!!"
          fi
        ''
      else ''
        echo "coke-up only works on macOS" >&2
        exit 1
      '';
  };
}
