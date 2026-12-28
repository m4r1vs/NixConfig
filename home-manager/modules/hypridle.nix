{
  lib,
  config,
  scripts,
  pkgs,
  osConfig ? {},
  ...
}:
with lib; let
  cfg = config.services.configured.hypridle;
  hasRgbTheme = osConfig.configured.openrgb.theme.enable or false;
  DIM_SCREEN_SECS = 5 * 60; # Dim Screen after 5 Minutes
  LOCK_SCREEN_SECS = 10 * 60; # Lock after 10
  SCREEN_OFF_SECS = 14 * 60; # Screen off after 14
  # Wrapped so hyprlang doesn't parse the Lua arguments
  dpmsOn = pkgs.writeShellScript "hypridle-dpms-on" "${pkgs.hyprland}/bin/hyprctl dispatch 'hl.dsp.dpms({ action = \"on\" })'";
  dpmsOff = pkgs.writeShellScript "hypridle-dpms-off" "${pkgs.hyprland}/bin/hyprctl dispatch 'hl.dsp.dpms({ action = \"off\" })'";
  # hyprlock only exits with 0 after an unlock. If it crashes, the session stays
  # locked with nothing to unlock it, so start it again (Hyprland accepts that
  # through `misc.allow_session_lock_restore`). Unlike the lock at boot, this one
  # never ends the session, because that would close all open windows.
  lockCmd = pkgs.writeShellScript "hypridle-lock" ''
    exec 8>"''${XDG_RUNTIME_DIR:-/tmp}/hypridle-lock.lock"
    if ! ${pkgs.util-linux}/bin/flock -n 8; then
      exit 0
    fi
    if ${pkgs.procps}/bin/pgrep -x hyprlock >/dev/null 2>&1; then
      exit 0
    fi
    # As at boot: a signal before hyprlock has its handler must not kill it
    trap "" USR2
    ${optionalString hasRgbTheme "/run/current-system/sw/bin/rgb-theme dim 8>&- </dev/null >/dev/null 2>&1 &"}
    failures=0
    while :; do
      started=$SECONDS
      status=0
      ${lib.getExe config.programs.hyprlock.package} 8>&- || status=$?
      if [ "$status" -eq 0 ]; then
        break
      fi
      # Give up only when it keeps failing right after the start
      if [ $((SECONDS - started)) -ge 60 ]; then
        failures=0
      fi
      failures=$((failures + 1))
      if [ "$failures" -ge 5 ]; then
        ${pkgs.util-linux}/bin/logger -t hypridle-lock "hyprlock exited with $status, giving up after $failures failures"
        break
      fi
      ${pkgs.util-linux}/bin/logger -t hypridle-lock "hyprlock exited with $status, starting it again"
      ${pkgs.coreutils}/bin/sleep 1
    done
    ${optionalString hasRgbTheme "/run/current-system/sw/bin/rgb-theme apply 8>&- </dev/null >/dev/null 2>&1 &"}
  '';
  afterSleep = pkgs.writeShellScript "hypridle-after-sleep" ''
    ${dpmsOn}
    ${optionalString config.services.configured.hyprsunset.enable "${scripts.nightlight} sync >/dev/null 2>&1 || true"}
  '';
in {
  options.services.configured.hypridle = {
    enable = mkEnableOption "Idle Daemon (start lockscreen automatically, etc..)";
  };
  config = mkIf cfg.enable {
    services.hypridle = {
      enable = true;
      settings = {
        general = {
          lock_cmd = "${lockCmd}"; # Do not lock if already locked
          before_sleep_cmd = "${lockCmd}"; # Do not lock if already locked
          on_lock_cmd = "${lockCmd}"; # Do not lock if already locked
          # Turn on display (if turned off) and re-sync solar night light
          after_sleep_cmd = "${afterSleep}";
          ignore_dbus_inhibit = false;
          ignore_systemd_inhibit = false;
          ignore_wayland_inhibit = false;
          inhibit_sleep = 3; # Do not sleep when Hyprlock wasn't launched
        };

        listener =
          [
            {
              timeout = DIM_SCREEN_SECS;
              on-timeout = "${pkgs.brightnessctl}/bin/brightnessctl -s set 20%";
              on-resume = "${pkgs.brightnessctl}/bin/brightnessctl -r";
            }
            {
              timeout = LOCK_SCREEN_SECS - 60;
              on-timeout = "${scripts.nixos-notify} -n nix-mascot-with-clock -e -t 50000 -h string:synchronous:hypridle \"Locking the Screen in a Minute\"";
              on-resume = "${scripts.nixos-notify} -n nix-mascot-with-clock -u low -e -t 10 -h string:synchronous:hypridle \"Locking the Screen in a Minute\"";
            }
            {
              timeout = SCREEN_OFF_SECS;
              on-timeout = "${dpmsOff}";
              on-resume = "${dpmsOn}";
            }
          ]
          ++ (
            builtins.concatLists (
              builtins.genList (
                i: let
                  seconds = i + 1;
                in [
                  {
                    timeout = LOCK_SCREEN_SECS - 12 + seconds;
                    on-timeout = "${scripts.nixos-notify} -n nix-mascot-with-clock -e -u low -h string:synchronous:hypridle \"Locking the Screen..\" \"in ${toString (11 - seconds)} Second${
                      if (seconds < 10)
                      then "s"
                      else ""
                    }\"";
                  }
                ]
              )
              10
            )
          )
          ++ [
            {
              timeout = LOCK_SCREEN_SECS;
              on-timeout = "loginctl lock-session";
            }
          ];
      };
    };
  };
}
