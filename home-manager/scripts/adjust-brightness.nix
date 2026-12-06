{
  pkgs,
  scripts,
  helpers,
  ...
}: let
  lg = helpers.lgUltragear;
  lgMonitorDesc = lg.description;
  hdrSdrMin = lg.hdrSdrMinMaxLuminance;
  hdrSdrMax = lg.settings.sdr_max_luminance;
in {
  adjust-brightness = helpers.mkScript {
    name = "adjust-brightness";
    runtimeInputs = [
      pkgs.brightnessctl
      pkgs.coreutils
      pkgs.ddcutil
      pkgs.hyprland
      pkgs.jq
      pkgs.util-linux
    ];
    text =
      # bash
      ''
        delta="''${1:-}"
        if ! [[ "$delta" =~ ^[+-][0-9]+$ ]]; then
          echo "Usage: adjust-brightness <+N|-N>" >&2
          exit 1
        fi

        sign="''${delta:0:1}"
        step="''${delta:1}"

        # On laptops with a kernel backlight, delegate to brightnessctl;
        # brightness-change-notify handles the OSD notification and external sync.
        for dev in /sys/class/backlight/*; do
          if [ -r "$dev/brightness" ] && [ -r "$dev/max_brightness" ]; then
            exec brightnessctl set "''${step}%''${sign}"
          fi
        done

        ${helpers.hyprEnv}
        ${helpers.ddcI2cBus}
        ${helpers.notifyBrightness}
        ensure_hypr_env

        runtime_dir="''${XDG_RUNTIME_DIR:-/tmp}"
        target_file="$runtime_dir/external-brightness-target"
        step_lock="$runtime_dir/external-brightness-step.lock"

        # Serialize rapid key repeats so read-modify-write of target_file never races.
        exec 8>"$step_lock"
        flock 8

        cur=""
        if [ -r "$target_file" ]; then
          read -r cur < "$target_file" 2>/dev/null || cur=""
        fi

        if ! [[ "$cur" =~ ^[0-9]+$ ]]; then
          monitor_info=$(
            hyprctl monitors -j 2>/dev/null \
              | jq -r --arg desc "${lgMonitorDesc}" '
                  [.[] | select(.description == $desc and (.disabled | not))]
                  | if length > 0 then
                      "\(.[0].name)\t\(.[0].colorManagementPreset // "srgb")\t\(((.[0].sdrMaxLuminance // ${toString hdrSdrMax}) | round))"
                    else empty end
                ' \
              || true
          )
          [ -n "$monitor_info" ] || exit 0
          IFS=$'\t' read -r connector preset cur_sdr_max <<< "$monitor_info"

          bus=$(find_i2c_bus "$connector" || true)
          hw_cur=""
          if [ -n "$bus" ]; then
            read -r _ _ _ hw_cur _ < <(ddcutil --bus "$bus" --sleep-multiplier .4 getvcp 10 --terse 2>/dev/null || true) || true
            if ! [[ "$hw_cur" =~ ^[0-9]+$ ]]; then
              invalidate_i2c_bus "$connector"
              hw_cur=""
            fi
          fi

          case "$preset" in
            hdr | hdredid)
              if [[ "$cur_sdr_max" =~ ^[0-9]+$ ]] && [ "$cur_sdr_max" -gt ${toString hdrSdrMin} ]; then
                cur=$(( 50 + ((10#$cur_sdr_max - ${toString hdrSdrMin}) * 50 + (${toString hdrSdrMax} - ${toString hdrSdrMin}) / 2) / (${toString hdrSdrMax} - ${toString hdrSdrMin}) ))
              elif [[ "$hw_cur" =~ ^[0-9]+$ ]]; then
                cur=$(( 10#$hw_cur / 2 ))
              else
                cur=100
              fi
              ;;
            *)
              if [[ "$hw_cur" =~ ^[0-9]+$ ]]; then
                cur="$hw_cur"
              else
                exit 0
              fi
              ;;
          esac
        fi

        if [ "$sign" = "+" ]; then
          next=$(( 10#$cur + 10#$step ))
        else
          next=$(( 10#$cur - 10#$step ))
        fi
        if [ "$next" -lt 0 ]; then
          next=0
        elif [ "$next" -gt 100 ]; then
          next=100
        fi

        printf '%s\n' "$next" > "$target_file"
        flock -u 8
        exec 8>&-

        notify_brightness "$next"
        (${scripts.sync-external-brightness} --debounce "$next" >/dev/null 2>&1 &)
      '';
  };
}
