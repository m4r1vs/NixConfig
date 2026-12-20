{
  pkgs,
  helpers,
  ...
}: {
  waybar-coolant = helpers.mkScript {
    name = "waybar-coolant";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.jq
      pkgs.liquidctl
      pkgs.util-linux
    ];
    text = ''
      device="''${1:-H150i Pro}"
      cache="''${XDG_RUNTIME_DIR:-/tmp}/waybar-coolant.json"

      emit_cached_or_empty() {
        if [ -f "$cache" ]; then
          cat "$cache"
        else
          printf '{"text":"","class":"unavailable"}\n'
        fi
      }

      read_status() {
        liquidctl --match "$device" status --json 2>/dev/null
      }

      raw=""
      if [ -d /run/rgb-theme ]; then
        exec 9</run/rgb-theme
        if ! flock -w 2 9; then
          emit_cached_or_empty
          exit 0
        fi
        raw="$(read_status || true)"
        flock -u 9
        exec 9<&-
      else
        raw="$(read_status || true)"
      fi

      if [ -z "$raw" ]; then
        emit_cached_or_empty
        exit 0
      fi

      out="$(printf '%s\n' "$raw" | jq -c '
        .[0] as $d
        | ($d.status // []) as $s
        | (first($s[] | select(.key == "Liquid temperature") | .value)) as $temp
        | if $temp == null then
            { text: "", class: "unavailable" }
          else
            ($temp | round) as $rounded
            | ([ $s[] | select(.key | test("^Fan [0-9]+ speed$")) | "\(.value | round)" ] | join(" / ")) as $fans
            | (first($s[] | select(.key == "Pump speed") | .value | round)) as $pump_rpm
            | (first($s[] | select(.key == "Pump mode") | .value)) as $pump_mode
            | (if $temp > 47 then "critical" else "normal" end) as $cls
            | {
                text: "󰏈 \($rounded)°C",
                class: $cls,
                tooltip: (
                  [
                    ($d.description // "Liquid Cooler"),
                    "󰏈 Coolant: \($temp) °C"
                  ]
                  + (if $fans != "" then ["󰈐 Fans: \($fans) rpm"] else [] end)
                  + (if $pump_rpm != null then
                      ["󰓅 Pump: \($pump_rpm) rpm" + (if $pump_mode != null then " (\($pump_mode))" else "" end)]
                    else [] end)
                  | join("\n")
                )
              }
          end
      ')" || {
        emit_cached_or_empty
        exit 0
      }

      printf '%s\n' "$out" > "$cache.tmp" && mv "$cache.tmp" "$cache"
      printf '%s\n' "$out"
    '';
  };
}
