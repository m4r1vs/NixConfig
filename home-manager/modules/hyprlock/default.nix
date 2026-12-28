/*
Lock screen in the style of Material 3 Expressive ("Each Its Own"), matching
rofi, Waybar and swaync: crisp wallpaper without blur, floating Flexoki surfaces
with soft shadows, and distinct M3 shapes for each widget (tab + leaf for date
and weather, media card in the colors of the album like the Spotify notifications
plus a wavy progress bar, Waybar-scalloped battery panel on laptops, soft-square user badge
with 8-lobe cookie, and a Rofi-twin @primary-container password pill with a
4-lobe clover badge that swaps to a 9-point error burst and shakes on auth fail).

Colors and 3x PNGs come from `~/.theme/hyprlock/current`, which
`scripts.material-theme` writes for each wallpaper and mode, and
`scripts.custom-dark-light-theme` switches between `dark` and `light`.
*/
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
  hasBattery = osConfig.configured.laptop.enable or false;
  hasFingerprint = osConfig.services.fprintd.enable or false;

  # hyprlock runs every cmd[] child synchronously and blocks its own exit until
  # they all finish - a hanging command keeps the dismissed lock screen alive.
  capped = cmd: "${pkgs.coreutils}/bin/timeout -k 1 4 ${cmd}";

  artDir = "${config.xdg.cacheHome}/hyprlock-art/card";
  themeDir = "${config.home.homeDirectory}/.theme/hyprlock/current";
  pad = 24;

  darkHex = removePrefix "#" theme.backgroundColor;
  lightHex = removePrefix "#" theme.backgroundColorLight;
  primHex = removePrefix "#" theme.primaryColor.hex;
  secHex = removePrefix "#" theme.secondaryColor.hex;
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
    # Recomputes the texts and images of the media card whenever a
    # player changes (and keeps the timecode/progress files fresh every 1s only
    # while hyprlock is running), signaling hyprlock via our async-signal-safe
    # SIGUSR2 eventfd handler when track or playback state changes.
    systemd.user.services.hyprlock-mpris-cache = {
      Unit = {
        Description = "Cache MPRIS metadata and M3 media card for hyprlock";
        PartOf = ["graphical-session.target"];
        After = ["graphical-session.target"];
        StartLimitIntervalSec = 60;
        StartLimitBurst = 5;
        X-Restart-Triggers = ["${scripts.mpris-hyprlock}"];
      };
      Service = {
        ExecStart = pkgs.writeShellScript "hyprlock-mpris-cache" ''
          DIR="''${XDG_RUNTIME_DIR:-/tmp}/hyprlock-mpris"
          mkdir -p -m 700 "$DIR"

          state_sig() {
            local text="" card="" play=""
            [ -r "$DIR/text" ] && text=$(<"$DIR/text") || true
            [ -r "$DIR/.cardkey" ] && IFS= read -r card < "$DIR/.cardkey" || true
            [ -r "$DIR/progress" ] && read -r _ play _ < "$DIR/progress" || true
            printf '%s|%s|%s' "$text" "$card" "$play"
          }

          # Only signal hyprlock instances whose SIGUSR2 handler is already armed
          # (SigCgt bit 11 = 0x800). Sending SIGUSR2 during dynamic linking or
          # early startup kills hyprlock with exit 140 (and ends a boot session).
          signal_hyprlock() {
            local pid cgt
            for pid in $(${pkgs.procps}/bin/pgrep -u "$UID" -x hyprlock 2>/dev/null || true); do
              cgt=$(${pkgs.gawk}/bin/awk '/^SigCgt:/ {print $2}' "/proc/$pid/status" 2>/dev/null || true)
              if [[ -n "$cgt" ]] && (( (0x''${cgt: -4} & 0x800) != 0 )); then
                kill -USR2 "$pid" 2>/dev/null || true
              fi
            done
          }

          # Tells hyprlock about anything new but the progress. Both the ticker below
          # and the watcher call it, so whoever finds a new song has to report it.
          update() {
            (
              ${pkgs.util-linux}/bin/flock 9
              local had_notified=0 prev=""
              if [ -e "$DIR/.notified" ]; then
                had_notified=1
                prev=$(cat "$DIR/.notified" 2>/dev/null || true)
              fi
              ${scripts.mpris-hyprlock} --write-cache "$DIR" || true
              sig=$(state_sig)
              if [ "$sig" != "$prev" ]; then
                printf '%s' "$sig" > "$DIR/.notified"
                # On cold boot with no active player, seed .notified silently
                # instead of signaling a just-starting hyprlock with nothing new.
                if [ "$had_notified" -eq 1 ] || [ -s "$DIR/text" ]; then
                  signal_hyprlock
                fi
              fi
            ) 9>"$DIR/.lock"
          }

          update

          # While locked and playing, refresh timecode & progress sync every 1s
          # (the images of the card stay cached; hyprlock polls time/progress at 1s).
          (
            while sleep 1; do
              if ${pkgs.procps}/bin/pgrep -x hyprlock >/dev/null 2>&1 \
                && [ -s "$DIR/text" ]; then
                update
              fi
            done
          ) &
          TICK_PID=$!
          trap 'kill "$TICK_PID" 2>/dev/null || true' EXIT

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
      sourceFirst = true;
      settings = {
        # Fallback defaults overridden by `source = ~/.theme/hyprlock/current/colors.conf`
        "$surface" = "rgb(${darkHex})";
        "$on_surface" = "rgb(${lightHex})";
        "$on_surface_variant" = "rgb(${lightHex})";
        "$primary" = "rgb(${primHex})";
        "$primary_container" = "rgb(${darkHex})";
        "$on_primary_container" = "rgb(${lightHex})";
        "$secondary_container" = "rgb(${darkHex})";
        "$on_secondary_container" = "rgb(${lightHex})";
        "$tertiary" = "rgb(${secHex})";
        "$tertiary_container" = "rgb(${darkHex})";
        "$on_tertiary_container" = "rgb(${lightHex})";
        "$error" = "rgb(ffb4ab)";
        "$error_container" = "rgb(93000a)";
        "$on_error_container" = "rgb(ffdad6)";
        "$clock_color" = "rgb(${lightHex})";
        "$clock_shadow_color" = "rgb(000000)";
        "$clock_shadow_size" = "4";
        "$clock_shadow_passes" = "3";
        "$clock_shadow_boost" = "0.58";

        source = "${themeDir}/colors.conf";

        general = {
          text_trim = true;
          hide_cursor = true;
          scale_widgets = true;
        };

        auth = {
          fingerprint = {
            enabled = hasFingerprint;
          };
          pam = {
            enabled = true;
          };
        };

        # M3 Expressive motion curves: effects (damping 1.0, never overshoots)
        # for fades and colors; expressive spatial spring for dots & width.
        animations = {
          enabled = true;
          bezier = [
            "m3effects, 0.34, 0.80, 0.34, 1.00"
            "m3spatial, 0.38, 1.21, 0.22, 1.00"
          ];
          animation = [
            "fadeIn, 1, 2.5, m3effects"
            "fadeOut, 1, 2.0, m3effects"
            "inputFieldColors, 1, 2.5, m3effects"
            "inputFieldFade, 1, 2.0, m3effects"
            "inputFieldDots, 1, 2.5, m3spatial"
            "inputFieldWidth, 1, 3.5, m3spatial"
            "labelTransition, 1, 5.5, m3spatial"
            "imageTransition, 1, 6, m3effects"
          ];
        };

        background = [
          {
            monitor = "";
            path = "${config.home.homeDirectory}/.active_wallpaper.jpg";
          }
        ];

        image =
          [
            # Detached Date Tab + Weather Leaf backdrop beneath the hero clock
            {
              path = "${themeDir}/date-weather.png";
              size = 46 + 2 * pad;
              rounding = 0;
              border_size = 0;
              halign = "center";
              valign = "center";
              position = "0, 146";
              zindex = 1;
            }
            # Media card like the Spotify notifications: the card in the main color
            # of the cover, the cover, and the badge of the player on top of it
            # (1x1 transparent PNGs when idle)
            {
              path = "${artDir}/card.png";
              size = 104 + 2 * pad;
              rounding = 0;
              border_size = 0;
              reload_time = 2;
              halign = "left";
              valign = "top";
              position = "0, 0";
              transition = "fade";
              zindex = 1;
            }
            {
              path = "${artDir}/cover.png";
              size = 80;
              rounding = 16; # 28 of the card without the padding of 12
              border_size = 0;
              reload_time = 2;
              halign = "left";
              valign = "top";
              position = "${toString (pad + 12)}, -${toString (pad + 12)}";
              transition = "wave";
              zindex = 2;
            }
            {
              path = "${artDir}/badge.png";
              size = 26;
              rounding = 0;
              border_size = 0;
              reload_time = 2;
              halign = "left";
              valign = "top";
              position = "${toString (pad + 63)}, -${toString (pad + 69)}";
              transition = "fade";
              zindex = 3;
            }
            # Soft-square user badge with 8-lobe cookie + vector person icon
            {
              path = "${themeDir}/user.png";
              size = 46 + 2 * pad;
              rounding = 0;
              border_size = 0;
              halign = "left";
              valign = "bottom";
              position = "0, 0";
              zindex = 1;
            }
            # Soft two-layer shadow behind the password pill (shakes in sync)
            {
              path = "${themeDir}/pw-shadow.png";
              size = 72 + 2 * pad;
              rounding = 0;
              border_size = 0;
              halign = "center";
              valign = "bottom";
              position = "0, ${toString (158 - pad)}";
              fail_shake = 12;
              zindex = 1;
            }
            # 4-lobe clover lock badge (swaps to 12-lobe check / 9-point error burst)
            {
              path = "${themeDir}/lock-clover.png";
              check_path = "${themeDir}/lock-check.png";
              fail_path = "${themeDir}/lock-fail.png";
              size = 52;
              rounding = 0;
              border_size = 0;
              halign = "center";
              valign = "bottom";
              position = "-172, 168";
              fail_shake = 12;
              zindex = 4;
            }
          ]
          ++ optionals hasBattery [
            # Waybar-twin half-rect + scalloped-right battery panel (laptops only)
            {
              path = "${themeDir}/battery.png";
              size = 46 + 2 * pad;
              rounding = 0;
              border_size = 0;
              halign = "right";
              valign = "top";
              position = "0, 0";
              zindex = 1;
            }
          ];

        label =
          [
            # Hero editorial clock. With `transition = "wave"` new letters push the
            # old ones down and out, and what stays the same stays in place, so
            # only the digits that change move
            {
              text = ''<span font_features="tnum=1">$TIME</span>'';
              transition = "wave";
              transition_distance = 0.5; # not down to the date
              font_family = "Clock BoldSerif";
              color = "$clock_color";
              font_size = 116;
              text_align = "center";
              halign = "center";
              valign = "center";
              position = "0, 266";
              shadow_size = "$clock_shadow_size";
              shadow_passes = "$clock_shadow_passes";
              shadow_color = "$clock_shadow_color";
              shadow_boost = "$clock_shadow_boost";
              zindex = 2;
            }
            # Date inside the left Tab
            {
              text = "cmd[update:60000] ${capped "${scripts.weather-status} --date-pango"}";
              transition = "wave";
              font_family = "SFProDisplay Nerd Font";
              color = "$on_surface";
              font_size = 14;
              text_align = "center";
              halign = "center";
              valign = "center";
              position = "-56, 146";
              zindex = 2;
            }
            # Weather inside the right Leaf
            {
              text = "cmd[update:600000] ${capped "${scripts.weather-status} --weather-pango"}";
              transition = "wave";
              font_family = "SFProDisplay Nerd Font";
              color = "$on_primary_container";
              font_size = 14;
              text_align = "center";
              halign = "center";
              valign = "center";
              position = "92, 146";
              zindex = 2;
            }
            # Media card labels (empty when no player is active). The song is one
            # label of up to three lines, centered above the progress wave
            {
              text = "cmd[update:2000:true] ${capped "${scripts.mpris-hyprlock} --read text"}";
              font_family = "SFProDisplay Nerd Font";
              color = "$on_surface";
              font_size = 13;
              text_align = "left";
              halign = "left";
              valign = "top_center";
              position = "${toString (pad + 106)}, -${toString (pad + 40)}";
              max_width = 294;
              transition = "wave";
              transition_distance = 0.7; # the lines are close to each other
              zindex = 4;
            }
            {
              text = "cmd[update:1000:true] ${capped "${scripts.mpris-hyprlock} --read time"}";
              font_family = "SFProDisplay Nerd Font";
              color = "$on_surface_variant";
              font_size = 10;
              text_align = "left";
              halign = "left";
              valign = "top_center";
              position = "${toString (pad + 324)}, -${toString (pad + 83)}";
              zindex = 4;
            }
            # Username inside the bottom-left soft-square badge
            {
              text = ''<span font_weight="600">${systemArgs.username}</span>'';
              font_family = "SFProDisplay Nerd Font";
              color = "$on_surface";
              font_size = 14;
              text_align = "left";
              halign = "left";
              valign = "bottom";
              position = "74, 38";
              zindex = 2;
            }
          ]
          ++ optionals hasBattery [
            # Battery percentage centered inside the top-right scalloped panel
            {
              text = "cmd[update:30000] ${capped "${scripts.battery-status} --pango"}";
              transition = "wave";
              font_family = "SFProDisplay Nerd Font";
              color = "$on_secondary_container";
              font_size = 13;
              text_align = "center";
              halign = "right_center";
              valign = "top_center";
              position = "-90, -47";
              zindex = 2;
            }
          ]
          ++ optionals hasFingerprint [
            # Subtle fingerprint status prompt beneath the password pill
            {
              text = ''<span font_weight="600">$FPRINTPROMPT</span>'';
              font_family = "SFProDisplay Nerd Font";
              color = "$clock_color";
              font_size = 12;
              text_align = "center";
              halign = "center";
              valign = "bottom";
              position = "0, 118";
              shadow_size = 2;
              shadow_passes = 3;
              shadow_color = "$clock_shadow_color";
              shadow_boost = 0.8;
              zindex = 2;
            }
          ];

        input-field = [
          {
            size = "416, 72";
            position = "0, 158";
            halign = "center";
            valign = "bottom";
            monitor = "";
            rounding = -1;
            outline_thickness = 2;
            text_pad_left = 62;
            fail_shake = 12;
            inner_color = "$primary_container";
            outer_color = "$primary_container";
            font_color = "$on_primary_container";
            check_color = "$tertiary";
            check_inner_color = "$tertiary_container";
            check_font_color = "$on_tertiary_container";
            fail_color = "$error";
            fail_inner_color = "$error_container";
            fail_font_color = "$on_error_container";
            capslock_color = "$tertiary";
            dots_center = true;
            dots_size = 0.24;
            dots_spacing = 0.38;
            dots_rounding = -1;
            fade_on_empty = false;
            font_family = "SFProDisplay Nerd Font";
            placeholder_text = "";
            check_text = ''<span font_weight="600">Checking…</span>'';
            fail_text = ''<span font_weight="700">Try Again</span>'';
            zindex = 2;
          }
        ];

        # Live GPU-rendered Pixel-style flowing squiggly media progress bar
        # (smoothly flattens when paused and hides completely when idle).
        wavy-progress = [
          {
            monitor = "";
            size = "206, 22";
            position = "${toString (pad + 106)}, -${toString (pad + 72)}";
            halign = "left";
            valign = "top";
            # The state file has the colors of the album
            color = "$primary";
            track_color = "$secondary_container";
            stroke = 4.2;
            amplitude = 3.8;
            wavelength = 24.0;
            speed = 1.75;
            gap = 5.0;
            knob_width = 4.0;
            knob_height = 14.0;
            state_file = "$XDG_RUNTIME_DIR/hyprlock-mpris/progress";
            reload_time = 1;
            zindex = 4;
          }
        ];
      };
    };
  };
}
