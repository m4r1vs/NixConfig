{
  helpers,
  pkgs,
  scripts,
  ...
}: {
  battery-notify = helpers.mkScript {
    name = "battery-notify";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.systemd
    ];
    text =
      # bash
      ''
        shopt -s nullglob

        LOW_PCT="''${BATTERY_NOTIFY_LOW_PCT:-15}"
        CRITICAL_PCT="''${BATTERY_NOTIFY_CRITICAL_PCT:-5}"
        HYSTERESIS_PCT="''${BATTERY_NOTIFY_HYSTERESIS_PCT:-3}"

        if ! [[ "$LOW_PCT" =~ ^[0-9]+$ && "$CRITICAL_PCT" =~ ^[0-9]+$ && "$HYSTERESIS_PCT" =~ ^[0-9]+$ ]]; then
          echo "Invalid battery-notify thresholds" >&2
          exit 1
        fi

        # Latch state: none -> low -> critical; resets on AC/charging or above LOW_PCT + HYSTERESIS_PCT
        notified="none"

        ac_online() {
          local p val
          for p in /sys/class/power_supply/{AC,ADP,ACAD}*; do
            if [ -r "$p/online" ] && read -r val < "$p/online" 2>/dev/null; then
              if [ "$val" = "1" ]; then
                return 0
              fi
            fi
          done
          return 1
        }

        check_battery() {
          local bats=(/sys/class/power_supply/BAT*)
          if [ "''${#bats[@]}" -eq 0 ]; then
            return 0
          fi

          local discharging=0
          local charging=0
          local bat status cap
          local energy_now=0 energy_full=0 energy_ok=1
          local charge_now=0 charge_full=0 charge_ok=1
          local cap_sum=0 cap_count=0
          local en ef cn cf

          for bat in "''${bats[@]}"; do
            [ -r "$bat/status" ] || continue
            read -r status < "$bat/status" 2>/dev/null || continue
            case "$status" in
              Discharging) discharging=1 ;;
              Charging) charging=1 ;;
            esac

            if [ "$energy_ok" -eq 1 ] && [ -r "$bat/energy_now" ] && [ -r "$bat/energy_full" ] \
              && read -r en < "$bat/energy_now" 2>/dev/null \
              && read -r ef < "$bat/energy_full" 2>/dev/null \
              && [[ "$en" =~ ^[0-9]+$ && "$ef" =~ ^[0-9]+$ ]] && [ "$ef" -gt 0 ]; then
              energy_now=$((energy_now + en))
              energy_full=$((energy_full + ef))
            else
              energy_ok=0
            fi

            if [ "$charge_ok" -eq 1 ] && [ -r "$bat/charge_now" ] && [ -r "$bat/charge_full" ] \
              && read -r cn < "$bat/charge_now" 2>/dev/null \
              && read -r cf < "$bat/charge_full" 2>/dev/null \
              && [[ "$cn" =~ ^[0-9]+$ && "$cf" =~ ^[0-9]+$ ]] && [ "$cf" -gt 0 ]; then
              charge_now=$((charge_now + cn))
              charge_full=$((charge_full + cf))
            else
              charge_ok=0
            fi

            if [ -r "$bat/capacity" ] && read -r cap < "$bat/capacity" 2>/dev/null && [[ "$cap" =~ ^[0-9]+$ ]]; then
              cap_sum=$((cap_sum + cap))
              cap_count=$((cap_count + 1))
            fi
          done

          local capacity=""
          if [ "$energy_ok" -eq 1 ] && [ "$energy_full" -gt 0 ]; then
            capacity=$((100 * energy_now / energy_full))
          elif [ "$charge_ok" -eq 1 ] && [ "$charge_full" -gt 0 ]; then
            capacity=$((100 * charge_now / charge_full))
          elif [ "$cap_count" -gt 0 ]; then
            capacity=$((cap_sum / cap_count))
          else
            return 0
          fi

          if [ "$capacity" -gt 100 ]; then
            capacity=100
          elif [ "$capacity" -lt 0 ]; then
            capacity=0
          fi

          if [ "$charging" -eq 1 ] || [ "$discharging" -eq 0 ] || ac_online; then
            if [ "$notified" = "critical" ]; then
              # Replace the sticky critical warning with a brief transient notice
              ${scripts.nixos-notify} \
                -u low \
                -e \
                -t 2500 \
                -n nix-mascot-charging \
                -h string:synchronous:battery-notify \
                "Battery Charging" \
                "Plugged in at ''${capacity}%." || true
            fi
            notified="none"
            return 0
          fi

          if [ "$capacity" -le "$CRITICAL_PCT" ]; then
            if [ "$notified" != "critical" ]; then
              ${scripts.nixos-notify} \
                -u critical \
                -t 0 \
                -n nix-mascot-panicked \
                -h string:synchronous:battery-notify \
                "Battery Critically Low" \
                "Battery at ''${capacity}%. Plug in power now." || true
              notified="critical"
            fi
          elif [ "$capacity" -le "$LOW_PCT" ]; then
            if [ "$notified" = "none" ]; then
              ${scripts.nixos-notify} \
                -u normal \
                -t 10000 \
                -n nix-mascot-low-battery \
                -h string:synchronous:battery-notify \
                "Low Battery" \
                "Battery at ''${capacity}%." || true
              notified="low"
            fi
          elif [ "$capacity" -ge $((LOW_PCT + HYSTERESIS_PCT)) ]; then
            notified="none"
          fi
        }

        check_battery

        # React to power_supply uevents instead of polling sysfs; the 60s timeout
        # is a fallback for firmware/drivers that skip intermediate capacity uevents.
        while true; do
          rc=0
          read -r -t 60 _ || rc=$?
          if [ "$rc" -eq 0 ]; then
            while read -r -t 0.2 _; do :; done
            check_battery
          elif [ "$rc" -gt 128 ]; then
            check_battery
          else
            break
          fi
        done < <(udevadm monitor --udev --subsystem-match=power_supply)

        exit 1
      '';
  };
}
