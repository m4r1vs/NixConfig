# Workstation presence probe for `hey-computer node` (`node.presence_cmd`).
#
# Emits compact JSON matching `PresenceCmdOutput` in hey-computer:
#   {"locked": bool, "idle_secs": int, "active_window_hint": string|null, "location_tag": string}
#
# Uses Hyprland (`hyprlock`, `hyprctl`) and systemd-logind (`loginctl`) on Linux.
{
  pkgs,
  lib,
  host,
  helpers,
  ...
}: {
  hey-computer-presence = helpers.mkScript {
    name = "hey-computer-presence";
    runtimeInputs =
      [
        pkgs.coreutils
        pkgs.gawk
        pkgs.jq
        pkgs.procps
      ]
      ++ lib.optionals (!host.isDarwin) [
        pkgs.hyprland
        pkgs.iproute2
        pkgs.systemd
      ];
    text =
      if host.isDarwin
      then ''
        # macOS uses hey-computer's built-in ioreg/JXA presence probe.
        printf '{"locked":false,"idle_secs":0,"active_window_hint":null,"location_tag":"mobile"}\n'
      ''
      else ''
        ${helpers.hyprLiveInstance}

        CONFIG_FILE="''${XDG_CONFIG_HOME:-$HOME/.config}/hey-computer/locations.json"

        locked="false"
        idle_secs=0
        active_window_hint=""

        # 1. Screen lock state: hyprlock process OR logind LockedHint.
        if pgrep -x hyprlock >/dev/null 2>&1; then
          locked="true"
        fi

        current_user="''${USER:-$(id -un)}"
        session_id="''${XDG_SESSION_ID:-}"
        if [ -z "$session_id" ]; then
          fallback_sid=""
          active_graphical_sid=""
          graphical_sid=""
          while IFS= read -r sid; do
            [ -n "$sid" ] || continue
            [ -n "$fallback_sid" ] || fallback_sid="$sid"
            stype=$(loginctl show-session "$sid" -p Type --value 2>/dev/null || true)
            sstate=$(loginctl show-session "$sid" -p State --value 2>/dev/null || true)
            if [ "$stype" = "wayland" ] || [ "$stype" = "x11" ]; then
              [ -n "$graphical_sid" ] || graphical_sid="$sid"
              if [ "$sstate" = "active" ]; then
                active_graphical_sid="$sid"
                break
              fi
            fi
          done < <(loginctl list-sessions --no-legend 2>/dev/null | awk -v u="$current_user" '$3 == u {print $1}' || true)
          session_id="''${active_graphical_sid:-''${graphical_sid:-$fallback_sid}}"
        fi

        if [ -n "$session_id" ]; then
          locked_hint=$(loginctl show-session "$session_id" -p LockedHint --value 2>/dev/null || true)
          if [ "$locked_hint" = "yes" ]; then
            locked="true"
          fi

          idle_hint=$(loginctl show-session "$session_id" -p IdleHint --value 2>/dev/null || true)
          if [ "$idle_hint" = "yes" ]; then
            idle_since_us=$(loginctl show-session "$session_id" -p IdleSinceHintMonotonic --value 2>/dev/null || printf '0')
            if [[ "$idle_since_us" =~ ^[0-9]+$ ]] && [ "$idle_since_us" -gt 0 ]; then
              now_secs=$(awk '{printf "%d", $1}' /proc/uptime 2>/dev/null || printf '0')
              idle_since_secs=$((idle_since_us / 1000000))
              if [ "$now_secs" -ge "$idle_since_secs" ]; then
                idle_secs=$((now_secs - idle_since_secs))
              fi
            fi
          fi
        fi

        # 2. Active window hint (omitted while locked for privacy).
        use_live_hyprland_instance
        if [ "$locked" = "false" ] && [ -n "''${HYPRLAND_INSTANCE_SIGNATURE:-}" ]; then
          active_window_hint=$(hyprctl activewindow -j 2>/dev/null | jq -r '
            if type == "object" and ((.address // "") != "" and (.address // "") != "0x0") then
              ((.class // .initialClass // "") | gsub("[\r\n\t]+"; " ")) as $cls
              | ((.title // "") | gsub("[\r\n\t]+"; " ")) as $title
              | (if ($cls | length) > 0 and ($title | length) > 0 then "\($cls): \($title)"
                 elif ($cls | length) > 0 then $cls
                 else $title end)
              | .[:120]
            else "" end
          ' 2>/dev/null || true)
        fi

        # 3. Location classification (monitors + optional user-local locations.json).
        monitors_json=$(hyprctl monitors -j 2>/dev/null || printf '[]')
        ips=$(ip -4 -o addr show scope global 2>/dev/null | jq -Rsc 'split("\n") | map(select(length > 0))' || printf '[]')
        gateways=$(ip -4 route show default 2>/dev/null | jq -Rsc 'split("\n") | map(select(length > 0))' || printf '[]')
        rules_json='{"work":{"monitors":["LS27D70xE","HK2YA02261"]},"home":{"monitors":["27GL850","912NTVSCD959"]}}'
        if [ -f "$CONFIG_FILE" ]; then
          rules_json=$(jq -c --argjson base "$rules_json" '$base * .' "$CONFIG_FILE" 2>/dev/null || printf '%s' "$rules_json")
        fi

        location_tag=$(jq -rn \
          --argjson rules "$rules_json" \
          --argjson monitors "$monitors_json" \
          --argjson ips "$ips" \
          --argjson gateways "$gateways" '
          def any_match($haystacks; $needles):
            ($needles // []) as $ns |
            if ($ns | length) == 0 then false
            else any($haystacks[]; . as $h | any($ns[]; . as $n | ($n | length) > 0 and ($h | ascii_downcase | contains($n | ascii_downcase))))
            end;
          ($monitors | map([.name, .description, .make, .model, .serial] | map(select(. != null)) | join(" "))) as $mon_strs |
          if (any_match($ips; $rules.work.ip_prefixes) or any_match($gateways; $rules.work.gateways) or any_match($mon_strs; $rules.work.monitors)) then
            "work"
          elif (any_match($ips; $rules.home.ip_prefixes) or any_match($gateways; $rules.home.gateways) or any_match($mon_strs; $rules.home.monitors)) then
            "home"
          else
            "other"
          end
        ' 2>/dev/null || printf 'other')

        jq -cn \
          --argjson locked "$locked" \
          --argjson idle_secs "$idle_secs" \
          --arg hint "$active_window_hint" \
          --arg location_tag "$location_tag" '
          {
            locked: $locked,
            idle_secs: $idle_secs,
            active_window_hint: (if ($hint | length) > 0 then $hint else null end),
            location_tag: $location_tag
          }
        '
      '';
  };
}
