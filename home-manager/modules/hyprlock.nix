{
  config,
  lib,
  pkgs,
  scripts,
  systemArgs,
  osConfig,
  ...
}:
with lib; let
  cfg = config.programs.configured.hyprlock;
  inherit (systemArgs) theme;

  # hyprlock runs every cmd[] child synchronously and blocks its own exit until
  # they all finish - a hanging command keeps the dismissed lock screen alive.
  capped = cmd: "${pkgs.coreutils}/bin/timeout -k 1 4 ${cmd}";
in {
  options.programs.configured.hyprlock = {
    enable = mkEnableOption "Enable custom hyprlock configuration";
    # Deprecated no-op kept so downstream hosts (e.g. yannix) setting
    # `programs.configured.hyprlock.scaling` continue to evaluate without
    # double-scaling now that hyprlock scales widgets from each output's
    # live Wayland scale via `general:scale_widgets`.
    scaling = mkOption {
      type = types.number;
      default = 1.0;
      description = "Deprecated no-op; hyprlock now scales widgets automatically to match each display's Hyprland scale.";
    };
  };

  config = mkIf cfg.enable {
    # Recomputes the media labels only when a player changes, so the labels
    # can poll the cache cheaply instead of each running playerctl, identify
    # and bc. Never signal hyprlock from here: its SIGUSR2 handler (0.9.7)
    # runs the label timers inside the signal handler, which takes
    # timersMutex and deadlocks the lock screen when the signal lands while
    # the timer thread holds that mutex.
    systemd.user.services.hyprlock-mpris-cache = {
      Unit = {
        Description = "Cache MPRIS metadata for the hyprlock media labels";
        PartOf = ["graphical-session.target"];
        After = ["graphical-session.target"];
        StartLimitIntervalSec = 60;
        StartLimitBurst = 5;
      };
      Service = {
        ExecStart = pkgs.writeShellScript "hyprlock-mpris-cache" ''
          DIR="''${XDG_RUNTIME_DIR:-/tmp}/hyprlock-mpris"
          mkdir -p -m 700 "$DIR"

          update() {
            ${scripts.mpris-hyprlock} --write-cache "$DIR" || true
          }

          update
          # Watch MPRIS D-Bus signals directly instead of `playerctl -a --follow`,
          # which calls g_error() (SIGABRT) when any session-bus player lacks a
          # Metadata property (e.g. Stremio or Bluetooth mpris-proxy).
          while read -r line; do
            case "$line" in
              sig*)
                # Players emit bursts of changes; update once per burst
                while read -r -t 0.15 _; do :; done
                update
                ;;
            esac
          done < <(
            ${pkgs.dbus}/bin/dbus-monitor --session --profile \
              "type='signal',interface='org.freedesktop.DBus.Properties',member='PropertiesChanged',path='/org/mpris/MediaPlayer2'" \
              "type='signal',interface='org.freedesktop.DBus',member='NameOwnerChanged',arg0namespace='org.mpris.MediaPlayer2'"
          )
          exit 1 # dbus-monitor died, let systemd restart us
        '';
        ExecStopPost = "${scripts.mpris-hyprlock} --clear-cache";
        LimitCORE = 0;
        Restart = "on-failure";
        RestartSec = 5;
        RestartSteps = 5;
        RestartMaxDelaySec = 60;
      };
      Install.WantedBy = ["graphical-session.target"];
    };

    programs.hyprlock = {
      enable = true;
      settings = {
        general = {
          text_trim = false;
          hide_cursor = true;
          scale_widgets = true;
        };
        auth = {
          fingerprint = {
            enabled = osConfig.services.fprintd.enable;
          };
          pam = {
            enabled = true;
          };
        };
        animations = {
          enabled = true;
          bezier = [
            "fade, 0.05, 0.9, 0.1, 1"
          ];
          animation = [
            "fade, 1, 5, fade"
            "inputFieldColors, 1, 3, fade"
          ];
        };
        background = [
          {
            path = "${config.home.homeDirectory}/.active_wallpaper.jpg";
          }
        ];
        label = [
          {
            text = "$TIME";
            font_family = "Clock BoldSerif";
            color = "rgba(${theme.backgroundColorLightRGB},0.86)";
            font_size = 74;
            text_align = "center";
            halign = "center";
            valign = "center";
            position = "0, 228";
            shadow_size = 4;
            shadow_passes = 4;
            shadow_color = "rgb(0,0,0)";
            shadow_boost = 0.5;
          }
          {
            text = "cmd[update:30000] ${capped scripts.battery-status}";
            color = "rgba(${theme.backgroundColorLightRGB}, 0.86)";
            font_size = 12;
            font_family = "SFProDisplay Nerd Font SemiBold";
            position = "-24, -24";
            text_align = "right";
            halign = "right";
            valign = "top";
            shadow_size = 2;
            shadow_passes = 3;
            shadow_color = "rgb(0,0,0)";
            shadow_boost = 0.9;
          }
          {
            text = "cmd[update:2000] ${capped "${scripts.mpris-hyprlock} --read title"}";
            color = "rgba(${theme.backgroundColorLightRGB}, 0.86)";
            font_size = 12;
            font_family = "SFProDisplay Nerd Font Bold";
            position = "118, -24";
            text_align = "left";
            halign = "left";
            valign = "top";
            shadow_size = 2;
            shadow_passes = 3;
            shadow_color = "rgb(0,0,0)";
            shadow_boost = 0.9;
          }
          {
            text = "cmd[update:2000] ${capped "${scripts.mpris-hyprlock} --read length"}";
            color = "rgba(${theme.backgroundColorLightRGB}, 0.56)";
            font_size = 12;
            font_family = "SFProDisplay Nerd Font SemiBold";
            position = "118, -80";
            text_align = "left";
            halign = "left";
            valign = "top";
            shadow_size = 2;
            shadow_passes = 3;
            shadow_color = "rgb(0,0,0)";
            shadow_boost = 0.9;
          }
          {
            text = "cmd[update:2000] ${capped "${scripts.mpris-hyprlock} --read source"}";
            color = "rgba(${theme.backgroundColorLightRGB}, 0.32)";
            font_size = 64;
            font_family = "SFProDisplay Nerd Font SemiBold";
            position = "0, -10";
            text_align = "left";
            zindex = 1;
            halign = "left";
            valign = "top";
            shadow_size = 2;
            shadow_passes = 3;
            shadow_color = "rgb(0,0,0)";
            shadow_boost = 0.9;
          }
          {
            text = "cmd[update:2000] ${capped "${scripts.mpris-hyprlock} --read artist"}";
            color = "rgba(${theme.backgroundColorLightRGB}, 0.56)";
            font_family = "SFProDisplay Nerd Font SemiBold";
            font_size = 12;
            position = "118, -46";
            text_align = "left";
            halign = "left";
            valign = "top";
            shadow_size = 2;
            shadow_passes = 3;
            shadow_color = "rgb(0,0,0)";
            shadow_boost = 0.9;
          }
          {
            text = "cmd[update:3600000] ${capped scripts.weather-status}";
            font_family = "SFProDisplay Nerd Font SemiBold";
            color = "rgba(${theme.backgroundColorLightRGB},0.72)";
            font_size = 15;
            text_align = "center";
            halign = "center";
            valign = "center";
            position = "0, 152";
            shadow_size = 2;
            shadow_passes = 3;
            shadow_color = "rgb(0,0,0)";
            shadow_boost = 1;
          }
          {
            text = " ${systemArgs.username}";
            color = "rgba(${theme.backgroundColorLightRGB}, 0.86)";
            font_size = 12;
            font_family = "SFProDisplay Nerd Font SemiBold";
            position = "24, 24";
            text_align = "left";
            halign = "left";
            valign = "bottom";
            shadow_size = 2;
            shadow_passes = 3;
            shadow_color = "rgb(0,0,0)";
            shadow_boost = 0.9;
          }
        ];
        input-field = [
          {
            size = "400, 72";
            position = "0, 172";
            halign = "center";
            valign = "bottom";
            monitor = "";
            dots_center = true;
            dots_size = 0.20;
            fade_on_empty = false;
            font_color = "rgba(${theme.backgroundColorLightRGB}, 0.86)";
            rounding = 0;
            check_color = "rgba(${theme.backgroundColorLightRGB}, 0.46)";
            inner_color = "rgba(0,0,0,0)";
            fail_color = "rgba(${theme.backgroundColorLightRGB}, 0.86)";
            outline_thickness = 0;
            font_family = "SFProDisplay Nerd Font SemiBold";
            fail_text = "Try Again";
            placeholder_text = " 󰌾 ";
            swap_font_color = true;
          }
        ];
        image = [
          {
            # Preloaded at startup from the stable path maintained by
            # hyprlock-mpris-cache and polled by mtime (no reload_cmd).
            path = "${config.xdg.cacheHome}/hyprlock-art/current";
            size = 82;
            rounding = 5;
            border_size = 0;
            rotate = 0;
            reload_time = 2;
            position = "24, -21";
            halign = "left";
            valign = "top";
            zindex = 2;
            shadow_size = 2;
            shadow_passes = 4;
            shadow_color = "rgb(0,0,0)";
            shadow_boost = 0.3;
          }
        ];
      };
    };
  };
}
