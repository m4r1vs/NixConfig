{pkgs, ...}: {
  waybar-gcal =
    pkgs.writeShellScript "waybar-gcal"
    ''
      # Runs every minute (so countdowns stay accurate) but only asks Google every
      # 15 minutes; the agenda is cached in XDG_RUNTIME_DIR in between.
      # Right-click deletes the cache and sends SIGRTMIN+9 to force a refetch.
      CACHE="''${XDG_RUNTIME_DIR:-/tmp}/waybar-gcal"
      mkdir -p -m 700 "$CACHE"
      gcal() { ${pkgs.coreutils}/bin/timeout -k 5 20 ${pkgs.gcalcli}/bin/gcalcli --nocolor "$@" 2>/dev/null; }

      if [ -z "$(${pkgs.findutils}/bin/find "$CACHE/fetched" -mmin -15 2>/dev/null)" ]; then
          # Looking ahead 2 days (172800 seconds), without --nostarted to handle "Ongoing"
          if gcal agenda "now" "2 days" --tsv > "$CACHE/events.tmp"; then
              mv "$CACHE/events.tmp" "$CACHE/events.tsv"
              gcal agenda now 7d > "$CACHE/tooltip.tmp" && mv "$CACHE/tooltip.tmp" "$CACHE/tooltip.txt"
              touch "$CACHE/fetched"
          fi
      fi

      # Titles come from other people's invites and Waybar renders text and
      # tooltip as Pango markup, so a "Q&A" would break the module
      escape_markup() { ${pkgs.gnused}/bin/sed -e 's/&/\&amp;/g' -e 's/</\&lt;/g' -e 's/>/\&gt;/g'; }

      output_json() {
          local tooltip
          tooltip=$(escape_markup 2>/dev/null < "$CACHE/tooltip.txt" || echo "No agenda available")
          ${pkgs.jq}/bin/jq -nc --arg text "$1" --arg tooltip "$tooltip" '{"text": $text, "tooltip": $tooltip}'
      }

      if [ ! -f "$CACHE/events.tsv" ]; then
          # Never fetched successfully: most likely not authenticated yet
          ${pkgs.jq}/bin/jq -nc '{"text": "Run gcalcli init first", "tooltip": ""}'
          exit 0
      fi

      event=$(cat "$CACHE/events.tsv")

      if [[ -z "$event" ]]; then
          output_json "󰃮"
          exit 0
      fi

      now_ts=$(${pkgs.coreutils}/bin/date +%s)
      today_date=$(${pkgs.coreutils}/bin/date +%Y-%m-%d)
      tomorrow_date=$(${pkgs.coreutils}/bin/date -d "tomorrow" +%Y-%m-%d)

      # Parse the output
      found=0
      while IFS= read -r line; do
          # Skip header or empty lines
          [[ -z "$line" ]] && continue
          [[ "$line" == "start_date"* ]] && continue
          [[ "$line" == "Start Date"* ]] && continue

          # Split by tab into fields
          # Fields: start_date, start_time, end_date, end_time, [link], title
          IFS=$'\t' read -r f0 f1 f2 f3 f4 f5 f6 rest <<< "$line"

          if [[ "$f4" == http* ]]; then
              s_date="$f0"; s_time="$f1"; e_date="$f2"; e_time="$f3"; title="$f5"
          else
              s_date="$f0"; s_time="$f1"; e_date="$f2"; e_time="$f3"; title="$f4"
          fi

          # Skip if we don't have enough data
          [[ -z "$s_date" || -z "$title" ]] && continue

          start_ts=$(${pkgs.coreutils}/bin/date -d "$s_date $s_time" +%s)
          # End time might be empty for all-day events, defaulting to end of day
          if [[ -z "$e_time" ]]; then
              end_ts=$(${pkgs.coreutils}/bin/date -d "$s_date 23:59" +%s)
          else
              end_ts=$(${pkgs.coreutils}/bin/date -d "''${e_date:-$s_date} $e_time" +%s)
          fi

          # Skip events that already ended
          if [[ "$now_ts" -gt "$end_ts" ]]; then
              continue
          fi

          # Found our candidate event
          found=1
          break
      done <<< "$event"

      if [[ "$found" -ne 1 ]]; then
          output_json "󰃮"
          exit 0
      fi

      title=$(printf '%s' "$title" | escape_markup)

      diff=$((start_ts - now_ts))

      # 1. Ongoing
      if [[ "$now_ts" -ge "$start_ts" && "$now_ts" -lt "$end_ts" ]]; then
          output_json "󰨱 <span weight='600'>Now: $title</span>"
          exit 0
      fi

      # 2. Today
      if [[ "$s_date" == "$today_date" ]]; then
          # In 5 hours or less
          if [[ "$diff" -gt 0 && "$diff" -le 18000 ]]; then
              if [[ "$diff" -le 3600 ]]; then
                  minutes=$((diff / 60))
                  output_json "󰨱 <span weight='600'>In $minutes minutes: $title</span>"
              else
                  # Use awk for one decimal place
                  hours=$(${pkgs.gawk}/bin/awk -v d="$diff" 'BEGIN { printf "%.1f", d / 3600 }')
                  output_json "󰨱 In $hours hours: $title"
              fi
          else
              if [[ -n "$s_time" ]]; then
                  output_json "󰃭 Today, $s_time: $title"
              else
                  output_json "󰃭 Today: $title"
              fi
          fi
          exit 0
      fi

      # 3. Tomorrow
      if [[ "$s_date" == "$tomorrow_date" ]]; then
          # Format time if not an all-day event
          if [[ -n "$s_time" ]]; then
              output_json "󰃭 Tomorrow, $s_time: $title"
          else
              output_json "󰃭 Tomorrow: $title"
          fi
          exit 0
      fi

      # 4. More than 2 days away (already filtered by agenda range, but good to double check)
      if [[ "$diff" -gt 172800 ]]; then
          output_json "󰃮"
          exit 0
      fi

      # 5. Future (within 2 days, but not today or tomorrow)
      day_name=$(${pkgs.coreutils}/bin/date -d "$s_date" "+%A")
      if [[ -n "$s_time" ]]; then
          output_json "󰃭 $day_name, $s_time: $title"
      else
          output_json "󰃭 $day_name: $title"
      fi
      exit 0
    '';
}
