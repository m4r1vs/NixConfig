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
  build = command:
    helpers.mkScript {
      name = "graceful-run";
      runtimeInputs = [
        pkgs.coreutils
        pkgs.psmisc
        pkgs.procps
        # systemctl, for the commands this runs
        pkgs.systemd
      ];
      text = ''
        ${helpers.timeGreeting {
          slots = [
            {
              from = 5;
              to = 13;
              text = "Goodbye  ";
            }
            {
              from = 13;
              to = 16;
              text = "Enjoy your Day  ";
            }
            {
              from = 16;
              to = 21;
              text = "Enjoy your Evening 󰖚 ";
            }
          ];
          night = "Goodnight, Nightowl 󰖔 ";
        }}
        GOODBYE_STRING=$(time_greeting)

        ${scripts.nixos-notify} -u low -n nix-mascot-waving-goodbye -e -t 10000 -h string:synchronous:startup-script "$GOODBYE_STRING" "I'm gracefully closing everything..." || true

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
in {
  # Closes what must not be killed, then runs a command: its arguments as a program
  # (`"${scripts.graceful-run}" systemctl reboot`), or a line of bash that is built
  # into it (`scripts.graceful-run "systemctl reboot"`)
  graceful-run = build ''exec "$@"'' // {__functor = _: build;};
}
