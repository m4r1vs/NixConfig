{
  config,
  helpers,
  lib,
  pkgs,
  scripts,
  systemArgs,
  ...
}: let
  browsers = config.home-manager.users.${systemArgs.username}.programs.configured.browser.resolved.all;
  processNames = lib.unique (map (b: b.processName) browsers);
in {
  gracefull-run = command:
    helpers.mkScript {
      name = "gracefull-run";
      runtimeInputs = [
        pkgs.coreutils
        pkgs.psmisc
        pkgs.procps
      ];
      text = ''
        hour=$(date +%-H)

        if (( hour >= 5 && hour < 13 )); then
          GOODBYE_STRING="Goodbye  "
        elif (( hour >= 13 && hour < 16 )); then
          GOODBYE_STRING="Enjoy your Day  "
        elif (( hour >= 16 && hour < 21 )); then
          GOODBYE_STRING="Enjoy your Evening 󰖚 "
        elif (( hour >= 21 || hour < 5 )); then
          GOODBYE_STRING="Goodnight, Nightowl 󰖔 "
        else
          GOODBYE_STRING="Goodbye, Time-traveller  "
        fi

        ${scripts.nixos-notify} -u low -e -t 10000 -h string:synchronous:startup-script "$GOODBYE_STRING" "I'm gracefully closing everything..." || true

        ${helpers.playSound "shutdown"}

        procs=(${lib.concatMapStringsSep " " lib.escapeShellArg processNames})

        for proc in "''${procs[@]}"; do
          killall -q -s TERM "$proc" || true
        done

        # Wait up to 10s for all browsers to finish flushing profiles cleanly
        for _ in $(seq 1 50); do
          still_running=0
          for proc in "''${procs[@]}"; do
            if pgrep -x "$proc" >/dev/null 2>&1; then
              still_running=1
              break
            fi
          done
          if [ "$still_running" -eq 0 ]; then
            break
          fi
          sleep 0.2
        done

        ${command}
      '';
    };
}
