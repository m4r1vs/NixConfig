# Shell-gated proactive automation for hey-computer (#26, #33, #34, plan-my-day):
# - `location`: classifies current environment as `work`, `home`, or `other`
#   using connected monitor descriptions/models (`hyprctl monitors -j`) and
#   optional user-local `~/.config/hey-computer/locations.json` rules (IP prefix,
#   default gateway, monitor substrings, or per-location `{city,latitude,longitude}`
#   overrides — keeping private IPs and network names out of git).
# - `weather [location]`: fetches today's Open-Meteo daily forecast using VPN-safe
#   coordinates, persists 14 days atomically in `weather-history.json`, and emits
#   a deterministic day-over-day delta (`changed`, `unchanged`, or `unavailable`).
# - `workday [--refresh] [--cached-only] [--json|--quiet]`: deterministic 0-token
#   multi-signal 3-calendar workday & StandUp detector backed by a 30-minute TTL
#   cache in `$STATE_DIR/workday.json` (mode `0600`). Queries personal primary,
#   work primary, and `de.german#holiday@group.v.calendar.google.com` via
#   `LocalDirectoryCredentialStore`, emitting `work_windows`, `work_minutes`,
#   `work_mode`, `standup_status`, and `standup_window`.
# - `collect-morning-digest`: fast 0-token pre-collector for hey-computer's native
#   `[scheduler.jobs.morning-digest]` cron (`*/5 5-14 * * *`). Queries
#   `hey-computer schedule show morning-digest --json` (`last_run_at`,
#   `last_status`, and `recent_turns[]`) with fail-closed fallback to
#   scheduler-injected `HEY_COMPUTER_SCHEDULE_*` env vars: exits 0 with empty
#   stdout when state cannot be verified, when today already
#   succeeded/suppressed/is active, when within a 15-minute failure retry
#   cooldown, or while locked/offline (bypassed when
#   `HEY_COMPUTER_SCHEDULE_MANUAL=1`); otherwise prints `date`, `location`,
#   `workday_*` / `work_*` / `standup_*`, and the deterministic `weather_*` block
#   so the scheduler wakes the agent.
# - `collect-pre-daily`: fast 0-token pre-collector for `[scheduler.jobs.pre-daily]`
#   (`weekdays 09:56`). Exits 0 with empty stdout while locked/offline, away from
#   work/home, on a `day_off`, or when `standup_status` is `declined`/`none`
#   (bypassed when `HEY_COMPUTER_SCHEDULE_MANUAL=1`); appends `active_roter_faden`
#   and `active_plan_tasks` when `$STATE_DIR/day-plan-$today.json` has
#   `pre_daily_sync == true`.
# - `collect-day-plan-checkin [slot_id]`: 0-token pre-collector gate for dynamic
#   day-plan reassessment check-ins. Requires `$STATE_DIR/day-plan-$today.json`,
#   defers `in 20m` (<= 2 times, before 18:00 local) if locked/offline or in a
#   live dual-calendar meeting (excluding `Arbeit`, `Focus:`, and day-plan blocks),
#   skips at 0 tokens if all `planned_items` are already ticked off in
#   `Journal/$today.md`, and otherwise prints structured key-values to wake the
#   reassessment turn.
# - `morning-digest` / `pre-daily`: manual CLI runners retained for ad-hoc testing.
# - `matchday [--refresh] [--cached-only] [--json] [--date YYYY-MM-DD] [--days N]`:
#   zero-LLM soccer fixture cache & formatter backed by `golazo matchday --json`
#   in `$STATE_DIR/matchday.json` (0600).
# - `collect-tornqvist-monthly` / `mark-tornqvist-imported`: beginning-of-month
#   window (starting on the 25th of the prior month through the 10th) gated by
#   `$STATE_DIR/tornqvist-seasonal.json`; automatically stops once imported.
# - `collect-pre-meeting` / `pre-meeting`: zero-token pre-meeting dossier gate
#   reading `$XDG_RUNTIME_DIR/waybar-gcal/events.tsv` locally (0 API calls) in
#   the 5-11m lookahead window, deduped in `$STATE_DIR/pre-meeting-seen.json`.
# - `collect-evening-wrapup` / `gather-evening-wrapup` / `write-evening-wrapup`
#   / `cancel-day-plan-checkins` / `evening-wrapup`: workday `work_windows`-aware
#   end-of-day wrap-up sharing `$STATE_DIR/evening-wrapup.json` with on-demand
#   runs, compacting today's git commits & `recall`, and atomically rewriting
#   `## Evening Wrap-Up` in `Journal/YYYY-MM-DD.md` without rollover checkboxes.
{
  pkgs,
  lib,
  config,
  systemArgs,
  host,
  scripts,
  helpers,
  ...
}: let
  hmCfg = config.home-manager.users.${systemArgs.username};
  hcCfg = hmCfg.programs.configured.hey-computer;
  heyComputer = lib.getExe hmCfg.programs.hey-computer.package;
  defaultCity = hmCfg.programs.configured.waybar.weatherLocation or "Hamburg";
  defaultLat = toString (hmCfg.services.configured.darkman.latitude or 53.54);
  defaultLon = toString (hmCfg.services.configured.darkman.longitude or 9.98);
  workEnabled = hcCfg.work.enable or (systemArgs.useWorkProfileByDefault or false);
  personalGoogleEmail =
    hcCfg.personalEmail
    or (
      if (systemArgs.useWorkProfileByDefault or false)
      then "marius.niveri@gmail.com"
      else systemArgs.git.email
    );
  workGoogleEmail =
    hcCfg.work.email
    or (
      if (systemArgs.useWorkProfileByDefault or false)
      then systemArgs.git.email
      else "marius@meetovo.de"
    );
  vaultDir =
    if (systemArgs.obsidianVault or null) != null
    then "${hmCfg.home.homeDirectory}/Documents/${systemArgs.obsidianVault}"
    else "";
  googleCredsDir =
    hcCfg.googleWorkspace.credentialsDir
    or "${hmCfg.xdg.stateHome}/google-workspace-mcp/credentials";
  googleWorkspacePython = pkgs.python3.withPackages (_: pkgs.google-workspace-mcp.dependencies);
  googleWorkspaceSitePackages = "${pkgs.google-workspace-mcp}/${pkgs.python3.sitePackages}";
  authorGitNames = lib.unique (
    lib.filter (s: s != "") [
      (systemArgs.git.name or "")
      (systemArgs.git.email or "")
      personalGoogleEmail
      (
        if workEnabled
        then workGoogleEmail
        else ""
      )
    ]
  );
  authorGitNamesFile = pkgs.writeText "hey-computer-git-authors.json" (builtins.toJSON authorGitNames);
  preDailyEnabled = hcCfg.proactive.preDaily.enable or workEnabled;
  preMeetingLookaheadMin = toString (hcCfg.proactive.preMeeting.lookaheadMinSecs or 300);
  preMeetingLookaheadMax = toString (hcCfg.proactive.preMeeting.lookaheadMaxSecs or 660);
  preMeetingSkipPatternsFile = pkgs.writeText "pre-meeting-skip-patterns.json" (
    builtins.toJSON (hcCfg.proactive.preMeeting.skipPatterns or [
      "^arbeit(?:\\b|[\\s:–—-]|$)"
      "^focus:"
      "\\[hey-computer:day-plan:"
      "\\b(?:lunch|mittagessen|pause|break|commute|pendeln|fahrt|gym|workout|sport|training|laufen|yoga|bouldern|einkaufen|groceries|haushalt|kochen|sleep|blocker?|hold|busy|tentative|buffer|no\\s+meetings|urlaub|frei|vacation|pto|krank|feiertag|ooo|out\\s+of\\s+office)\\b"
    ])
  );
  eveningDefaultTime = hcCfg.proactive.eveningWrapup.defaultTime or "17:45";
  eveningLeadMinutes = toString (hcCfg.proactive.eveningWrapup.leadMinutes or 15);
  eveningEarliestTime = hcCfg.proactive.eveningWrapup.earliestTime or "14:00";
  eveningLatestTime = hcCfg.proactive.eveningWrapup.latestTime or "20:30";
  hasGolazo = host.isDev or false;

  /*
  The Python programs live in hey-computer-proactive/, and writePython3 runs
  flake8 on them at build time. Callers start them with an explicit
  interpreter (googleWorkspacePython for the calendar ones), so the shebang
  writePython3 adds goes unused.
  */
  localNewsScript = pkgs.writers.writePython3 "hey-computer-local-news.py" {
    flakeIgnore = ["E501" "W503"];
  } (builtins.readFile ./hey-computer-proactive/local-news.py);

  radioScheduleScript = pkgs.writers.writePython3 "hey-computer-radio-schedule.py" {
    flakeIgnore = ["E501" "W503"];
  } (builtins.readFile ./hey-computer-proactive/radio-schedule.py);

  /*
  Google Workspace credentials of `email` from the google-workspace-mcp store,
  refreshed (and written back with the script's own atomic JSON writer,
  `writeJson`) when expired. Shared by the workday and check-in scripts.
  */
  loadValidCredsPy = writeJson:
    builtins.replaceStrings ["@writeJson@"] [writeJson]
    (builtins.readFile ./hey-computer-proactive/load-valid-creds.py.in);

  # Reads one of the Python programs, putting the loader in place of its
  # `# @loadValidCreds@` line
  withLoadValidCreds = writeJson: file:
    builtins.replaceStrings ["# @loadValidCreds@"] [(loadValidCredsPy writeJson)] (builtins.readFile file);

  workdayCheckScript = pkgs.writers.writePython3 "hey-computer-workday.py" {
    flakeIgnore = ["E501" "W503"];
  } (withLoadValidCreds "write_json_atomic" ./hey-computer-proactive/workday.py);

  checkinGateScript = pkgs.writers.writePython3 "hey-computer-checkin-gate.py" {
    flakeIgnore = ["E501" "W503"];
  } (withLoadValidCreds "_write_json_atomic" ./hey-computer-proactive/checkin-gate.py);

  morningDigestPromptFile =
    pkgs.writeText "morning-digest-prompt.txt" hcCfg.proactive.prompts.morningDigest;

  preDailyPromptFile =
    pkgs.writeText "pre-daily-prompt.txt" hcCfg.proactive.prompts.preDaily;

  tornqvistMonthlyPromptFile =
    pkgs.writeText "tornqvist-monthly-prompt.txt" (hcCfg.proactive.prompts.tornqvistMonthly or "");

  preMeetingPromptFile =
    pkgs.writeText "pre-meeting-prompt.txt" (hcCfg.proactive.prompts.preMeeting or "");

  eveningWrapupPromptFile =
    pkgs.writeText "evening-wrapup-prompt.txt" (hcCfg.proactive.prompts.eveningWrapup or "");

  preMeetingCheckScript = pkgs.writers.writePython3 "hey-computer-pre-meeting.py" {
    flakeIgnore = ["E501" "W503"];
  } (builtins.readFile ./hey-computer-proactive/pre-meeting.py);

  eveningWrapupCollectScript = pkgs.writers.writePython3 "hey-computer-evening-collect.py" {
    flakeIgnore = ["E501" "W503"];
  } (builtins.readFile ./hey-computer-proactive/evening-collect.py);

  eveningWrapupWriteScript = pkgs.writers.writePython3 "hey-computer-evening-write.py" {
    flakeIgnore = ["E501" "W503"];
  } (builtins.readFile ./hey-computer-proactive/evening-write.py);
in {
  hey-computer-proactive = helpers.mkScript {
    name = "hey-computer-proactive";
    runtimeInputs =
      [
        pkgs.coreutils
        pkgs.curl
        pkgs.dbus
        pkgs.git
        pkgs.gnugrep
        pkgs.hyprland
        pkgs.iproute2
        pkgs.jq
        pkgs.libnotify
        pkgs.procps
      ]
      ++ lib.optional hasGolazo pkgs.golazo;
    text =
      # bash
      ''
                STATE_DIR="''${XDG_STATE_HOME:-$HOME/.local/state}/hey-computer/proactive"
                CONFIG_FILE="''${XDG_CONFIG_HOME:-$HOME/.config}/hey-computer/locations.json"
                FAIL_LOG="$STATE_DIR/failures.log"
                WEATHER_HISTORY="$STATE_DIR/weather-history.json"
                WEATHER_GEOCACHE="$STATE_DIR/weather-geocache.json"
                WORKDAY_CACHE="$STATE_DIR/workday.json"
                DEFAULT_WEATHER_CITY=${lib.escapeShellArg defaultCity}
                DEFAULT_WEATHER_LAT=${lib.escapeShellArg defaultLat}
                DEFAULT_WEATHER_LON=${lib.escapeShellArg defaultLon}
                WORK_ENABLED=${lib.escapeShellArg (
          if workEnabled
          then "1"
          else "0"
        )}
                PERSONAL_GOOGLE_EMAIL=${lib.escapeShellArg personalGoogleEmail}
                WORK_GOOGLE_EMAIL=${lib.escapeShellArg (
          if workEnabled
          then workGoogleEmail
          else ""
        )}
                GOOGLE_CREDS_DIR=${lib.escapeShellArg googleCredsDir}
                DEFAULT_VAULT_DIR=${lib.escapeShellArg vaultDir}
                VAULT_DIR="''${HEY_COMPUTER_VAULT_DIR:-$DEFAULT_VAULT_DIR}"
                DEFAULT_HEY_COMPUTER_BIN=${lib.escapeShellArg heyComputer}
                HEY_COMPUTER_BIN="''${HEY_COMPUTER_BIN:-$DEFAULT_HEY_COMPUTER_BIN}"
                WORKDAY_TTL_SECS=1800
                WORKDAY_UNKNOWN_TTL_SECS=120
                ALERT_COOLDOWN_SECS=14400 # 4 hours
                MATCHDAY_CACHE="$STATE_DIR/matchday.json"
                GOLAZO_ENABLED=${lib.escapeShellArg (
          if hasGolazo
          then "1"
          else "0"
        )}
                DEFAULT_GOLAZO_BIN=${lib.escapeShellArg (
          if hasGolazo
          then lib.getExe' pkgs.golazo "golazo"
          else ""
        )}
                GOLAZO_BIN="''${GOLAZO_BIN:-$DEFAULT_GOLAZO_BIN}"
                MATCHDAY_TZ="''${MATCHDAY_TZ:-Europe/Berlin}"
                MATCHDAY_TTL_SECS=1800
                MATCHDAY_LIVE_TTL_SECS=120
                MATCHDAY_UNAVAILABLE_TTL_SECS=300
                DEFAULT_NEWSBOAT_CTL_BIN=${lib.escapeShellArg (toString scripts.newsboat-ctl)}
                NEWSBOAT_CTL_BIN="''${NEWSBOAT_CTL_BIN:-$DEFAULT_NEWSBOAT_CTL_BIN}"
                NEWS_SEEN="$STATE_DIR/news-seen.json"
                DEFAULT_AOTD_BIN=${lib.escapeShellArg (toString scripts.random-album-of-the-day)}
                AOTD_BIN="''${AOTD_BIN:-$DEFAULT_AOTD_BIN}"
                TORNQVIST_STATE="$STATE_DIR/tornqvist-seasonal.json"
                DEFAULT_TORNQVIST_BIN=${lib.escapeShellArg (toString scripts.tornqvist-seasonal)}
                TORNQVIST_BIN="''${TORNQVIST_BIN:-$DEFAULT_TORNQVIST_BIN}"
                GCAL_CACHE_FILE="''${HEY_COMPUTER_GCAL_CACHE_FILE:-''${XDG_RUNTIME_DIR:-/tmp}/waybar-gcal/events.tsv}"
                PRE_MEETING_SEEN="$STATE_DIR/pre-meeting-seen.json"
                PRE_DAILY_ENABLED=${lib.escapeShellArg (
          if preDailyEnabled
          then "1"
          else "0"
        )}
                PRE_MEETING_LOOKAHEAD_MIN_SECS=${lib.escapeShellArg preMeetingLookaheadMin}
                PRE_MEETING_LOOKAHEAD_MAX_SECS=${lib.escapeShellArg preMeetingLookaheadMax}
                EVENING_STATE="$STATE_DIR/evening-wrapup.json"
                EVENING_DEFAULT_TIME=${lib.escapeShellArg eveningDefaultTime}
                EVENING_LEAD_MINUTES=${lib.escapeShellArg eveningLeadMinutes}
                EVENING_EARLIEST_TIME=${lib.escapeShellArg eveningEarliestTime}
                EVENING_LATEST_TIME=${lib.escapeShellArg eveningLatestTime}

                install -d -m 700 "$STATE_DIR"

                write_json_atomic() {
                  local target="$1"
                  local content="$2"
                  local tmp
                  tmp=$(mktemp "$STATE_DIR/.tmp.XXXXXX") || return 1
                  chmod 600 "$tmp"
                  if printf '%s\n' "$content" > "$tmp" && mv -f "$tmp" "$target"; then
                    return 0
                  fi
                  rm -f "$tmp"
                  return 1
                }

                log_failure() {
                  local check="$1"
                  local msg="$2"
                  local ts
                  ts=$(date -Iseconds)
                  printf '%s [%s] %s\n' "$ts" "$check" "$msg" >> "$FAIL_LOG"

                  local stamp="$STATE_DIR/last-alert-$check"
                  local now last=0
                  now=$(date +%s)
                  if [ -f "$stamp" ]; then
                    last=$(cat "$stamp" 2>/dev/null || printf '0')
                  fi
                  if [ $((now - last)) -ge "$ALERT_COOLDOWN_SECS" ]; then
                    printf '%s\n' "$now" > "$stamp"
                    notify-send -e --app-name=hey-computer --urgency=normal \
                      "Proactive check failed ($check)" "$msg" >/dev/null 2>&1 || true
                  fi
                }

                ${helpers.keyringState}
                # A keyring in an unknown state counts as locked
                session_unlocked() {
                  if pgrep -x hyprlock >/dev/null 2>&1; then
                    return 1
                  fi
                  [ "$(keyring_state)" = unlocked ]
                }

                ${helpers.hyprLiveInstance}

                network_online() {
                  ip -4 route show default 2>/dev/null | grep -q '^default ' \
                    || ip -6 route show default 2>/dev/null | grep -q '^default '
                }

                daemon_ready() {
                  local status_json agent
                  status_json=$(${heyComputer} status --json 2>/dev/null) || return 1
                  agent=$(jq -r '.agent // "down"' <<<"$status_json" 2>/dev/null || printf 'down')
                  [ "$agent" != "down" ] && [ "$agent" != "locked" ]
                }

                classify_location() {
                  use_live_hyprland_instance
                  local monitors_json="" ips="" gateways="" rules_json='{"work":{"monitors":["LS27D70xE","HK2YA02261"]},"home":{"monitors":["27GL850","912NTVSCD959"]}}'
                  monitors_json=$(hyprctl monitors -j 2>/dev/null || printf '[]')
                  ips=$(ip -4 -o addr show scope global 2>/dev/null | jq -Rsc 'split("\n") | map(select(length > 0))' || printf '[]')
                  gateways=$(ip -4 route show default 2>/dev/null | jq -Rsc 'split("\n") | map(select(length > 0))' || printf '[]')

                  if [ -f "$CONFIG_FILE" ]; then
                    rules_json=$(jq -c --argjson base "$rules_json" '$base * .' "$CONFIG_FILE" 2>/dev/null || printf '%s' "$rules_json")
                  fi

                  jq -rn \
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
                  ' 2>/dev/null || printf 'other\n'
                }

                run_and_wait_task() {
                  local check="$1"
                  local stamp="$2"
                  local today="$3"
                  local prompt="$4"
                  local task_id task_json status err_msg deadline

                  if ! task_id=$(${heyComputer} ask --print-id --profile deep --suppress-token HEARTBEAT_OK "$prompt" 2>/dev/null) \
                    || ! [[ "$task_id" =~ ^[0-9]+$ ]]; then
                    log_failure "$check" "failed to submit $check task to hey-computer."
                    return 1
                  fi

                  # Wait up to 20 minutes for the queued/running turn to
                  # reach a terminal status so `.last` is only stamped on real success
                  # and execution errors (such as LimitReached) land in failures.log.
                  deadline=$(( $(date +%s) + 1200 ))
                  while [ "$(date +%s)" -lt "$deadline" ]; do
                    sleep 2
                    if ! task_json=$(${heyComputer} recall --id "$task_id" --json 2>/dev/null); then
                      continue
                    fi
                    status=$(jq -r '.status // ""' <<<"$task_json" 2>/dev/null || true)
                    case "$status" in
                    completed|suppressed)
                      printf '%s\n' "$today" > "$stamp"
                      return 0
                      ;;
                    failed|cancelled)
                      err_msg=$(jq -r '.error_message // .fail_reason // "task failed"' <<<"$task_json" 2>/dev/null || printf 'task failed')
                      log_failure "$check" "task #$task_id $status: $err_msg"
                      return 1
                      ;;
                    esac
                  done

                  log_failure "$check" "timed out waiting for background task #$task_id"
                  return 1
                }

                resolve_weather_coords() {
                  local loc="$1"
                  local city="$DEFAULT_WEATHER_CITY"
                  local lat="$DEFAULT_WEATHER_LAT"
                  local lon="$DEFAULT_WEATHER_LON"
                  local cfg_city="" cfg_lat="" cfg_lon=""

                  if [ -f "$CONFIG_FILE" ]; then
                    local cfg_lines=()
                    mapfile -t cfg_lines < <(
                      jq -r --arg loc "$loc" '
                        (.[$loc] // {}) as $e |
                        (if ($e.city | type) == "string" then $e.city else "" end),
                        (if ($e.latitude | type) == "number" then ($e.latitude | tostring) else "" end),
                        (if ($e.longitude | type) == "number" then ($e.longitude | tostring) else "" end)
                      ' "$CONFIG_FILE" 2>/dev/null || true
                    )
                    cfg_city="''${cfg_lines[0]:-}"
                    cfg_lat="''${cfg_lines[1]:-}"
                    cfg_lon="''${cfg_lines[2]:-}"
                  fi

                  if [ -n "$cfg_lat" ] && [ -n "$cfg_lon" ]; then
                    lat="$cfg_lat"
                    lon="$cfg_lon"
                    if [ -n "$cfg_city" ]; then
                      city="$cfg_city"
                    fi
                  elif [ -n "$cfg_city" ]; then
                    if [ "''${cfg_city,,}" = "''${DEFAULT_WEATHER_CITY,,}" ]; then
                      city="$cfg_city"
                    else
                      local city_key="''${cfg_city,,}"
                      local cached=()
                      if [ -f "$WEATHER_GEOCACHE" ]; then
                        mapfile -t cached < <(
                          jq -r --arg k "$city_key" '
                            .[$k] | select(type == "object" and (.lat | type) == "number" and (.lon | type) == "number") |
                            (.lat | tostring), (.lon | tostring)
                          ' "$WEATHER_GEOCACHE" 2>/dev/null || true
                        )
                      fi
                      if [ -n "''${cached[0]:-}" ] && [ -n "''${cached[1]:-}" ]; then
                        city="$cfg_city"
                        lat="''${cached[0]}"
                        lon="''${cached[1]}"
                      else
                        local geo_resp="" geo_lines=()
                        if geo_resp=$(curl -fsSL --connect-timeout 3 --max-time 5 --get \
                          --data-urlencode "name=$cfg_city" \
                          --data-urlencode "count=1" \
                          --data-urlencode "language=en" \
                          --data-urlencode "format=json" \
                          "https://geocoding-api.open-meteo.com/v1/search" 2>/dev/null); then
                          mapfile -t geo_lines < <(
                            jq -r '
                              (.results[0] // empty) |
                              select((.latitude | type) == "number" and (.longitude | type) == "number") |
                              (.latitude | tostring), (.longitude | tostring)
                            ' <<<"$geo_resp" 2>/dev/null || true
                          )
                        fi
                        if [ -n "''${geo_lines[0]:-}" ] && [ -n "''${geo_lines[1]:-}" ]; then
                          city="$cfg_city"
                          lat="''${geo_lines[0]}"
                          lon="''${geo_lines[1]}"
                          local existing_cache="{}" updated_cache=""
                          if [ -f "$WEATHER_GEOCACHE" ]; then
                            existing_cache=$(jq -c 'if type == "object" then . else {} end' "$WEATHER_GEOCACHE" 2>/dev/null || printf '{}')
                          fi
                          if updated_cache=$(jq -c --arg k "$city_key" --arg city "$city" --argjson lat "$lat" --argjson lon "$lon" \
                            '. + {($k): {city: $city, lat: $lat, lon: $lon}}' <<<"$existing_cache" 2>/dev/null); then
                            write_json_atomic "$WEATHER_GEOCACHE" "$updated_cache" || true
                          fi
                        fi
                      fi
                    fi
                  fi

                  jq -cn --arg city "$city" --argjson lat "$lat" --argjson lon "$lon" \
                    '{city: $city, lat: $lat, lon: $lon}'
                }

                fetch_weather_snapshot() {
                  local today="$1"
                  local coords_json="$2"
                  local city lat lon api_json
                  city=$(jq -r '.city' <<<"$coords_json")
                  lat=$(jq -r '.lat' <<<"$coords_json")
                  lon=$(jq -r '.lon' <<<"$coords_json")

                  api_json=$(curl -fsSL --connect-timeout 3 --max-time 5 --get \
                    --data-urlencode "latitude=$lat" \
                    --data-urlencode "longitude=$lon" \
                    --data-urlencode "daily=weather_code,temperature_2m_max,temperature_2m_min,apparent_temperature_max,apparent_temperature_min,precipitation_sum,precipitation_probability_max,wind_gusts_10m_max,sunrise,sunset" \
                    --data-urlencode "timezone=auto" \
                    --data-urlencode "forecast_days=1" \
                    "https://api.open-meteo.com/v1/forecast" 2>/dev/null) || return 1

                  jq -c --arg today "$today" --arg city "$city" --argjson lat "$lat" --argjson lon "$lon" '
                    def wmo_bucket($c):
                      if ($c == 0 or $c == 1) then "clear"
                      elif $c == 2 then "partly_cloudy"
                      elif $c == 3 then "overcast"
                      elif ($c == 45 or $c == 48) then "fog"
                      elif ($c == 51 or $c == 53 or $c == 55) then "drizzle"
                      elif ($c == 56 or $c == 57 or $c == 66 or $c == 67) then "freezing_rain"
                      elif ($c == 61 or $c == 63 or $c == 80 or $c == 81) then "rain"
                      elif ($c == 65 or $c == 82) then "heavy_rain"
                      elif ($c == 71 or $c == 73 or $c == 75 or $c == 77 or $c == 85 or $c == 86) then "snow"
                      elif ($c == 95 or $c == 96 or $c == 99) then "thunderstorm"
                      else "unknown"
                      end;
                    def wmo_label($c):
                      if $c == 0 then "clear sky"
                      elif $c == 1 then "mainly clear"
                      elif $c == 2 then "partly cloudy"
                      elif $c == 3 then "overcast"
                      elif $c == 45 then "fog"
                      elif $c == 48 then "rime fog"
                      elif $c == 51 then "light drizzle"
                      elif $c == 53 then "drizzle"
                      elif $c == 55 then "dense drizzle"
                      elif ($c == 56 or $c == 57) then "freezing drizzle"
                      elif $c == 61 then "light rain"
                      elif $c == 63 then "rain"
                      elif $c == 65 then "heavy rain"
                      elif ($c == 66 or $c == 67) then "freezing rain"
                      elif $c == 71 then "light snow"
                      elif $c == 73 then "snow"
                      elif $c == 75 then "heavy snow"
                      elif $c == 77 then "snow grains"
                      elif $c == 80 then "light showers"
                      elif $c == 81 then "rain showers"
                      elif $c == 82 then "heavy showers"
                      elif $c == 85 then "snow showers"
                      elif $c == 86 then "heavy snow showers"
                      elif $c == 95 then "thunderstorm"
                      elif ($c == 96 or $c == 99) then "thunderstorm with hail"
                      else "mixed conditions"
                      end;
                    .daily as $d |
                    select(
                      ($d | type) == "object"
                      and (($d.weather_code[0] // null) | type) == "number"
                      and (($d.temperature_2m_max[0] // null) | type) == "number"
                      and (($d.temperature_2m_min[0] // null) | type) == "number"
                    ) |
                    ($d.weather_code[0] | floor) as $code |
                    {
                      date: $today,
                      city: $city,
                      lat: $lat,
                      lon: $lon,
                      weather_code: $code,
                      condition: wmo_bucket($code),
                      condition_label: wmo_label($code),
                      temp_max: $d.temperature_2m_max[0],
                      temp_min: $d.temperature_2m_min[0],
                      feels_max: ($d.apparent_temperature_max[0] // $d.temperature_2m_max[0]),
                      feels_min: ($d.apparent_temperature_min[0] // $d.temperature_2m_min[0]),
                      precip_mm: ($d.precipitation_sum[0] // 0),
                      precip_prob_pct: ($d.precipitation_probability_max[0] // 0),
                      wind_gust_kmh: ($d.wind_gusts_10m_max[0] // 0),
                      sunrise: (($d.sunrise[0] // "") | split("T")[1] // .),
                      sunset: (($d.sunset[0] // "") | split("T")[1] // .)
                    }
                  ' <<<"$api_json" 2>/dev/null
                }

                evaluate_weather_delta() {
                  local history_json="$1"
                  local today="$2"
                  local yesterday="$3"

                  jq -r --arg today "$today" --arg yesterday "$yesterday" '
                    def wmo_bucket($c):
                      if ($c == 0 or $c == 1) then "clear"
                      elif $c == 2 then "partly_cloudy"
                      elif $c == 3 then "overcast"
                      elif ($c == 45 or $c == 48) then "fog"
                      elif ($c == 51 or $c == 53 or $c == 55) then "drizzle"
                      elif ($c == 56 or $c == 57 or $c == 66 or $c == 67) then "freezing_rain"
                      elif ($c == 61 or $c == 63 or $c == 80 or $c == 81) then "rain"
                      elif ($c == 65 or $c == 82) then "heavy_rain"
                      elif ($c == 71 or $c == 73 or $c == 75 or $c == 77 or $c == 85 or $c == 86) then "snow"
                      elif ($c == 95 or $c == 96 or $c == 99) then "thunderstorm"
                      else "unknown"
                      end;
                    def round1: ((. * 10) | round) / 10;
                    def round2: ((. * 100) | round) / 100;
                    def signed1: round1 | if . > 0 then "+\(.)" else "\(.)" end;
                    def fmt_day($s):
                      ($s.condition_label // (wmo_bucket($s.weather_code // -1) | gsub("_"; " "))) as $cond |
                      "\($cond), \($s.temp_min | round1)..\($s.temp_max | round1)°C (feels \($s.feels_min | round1)..\($s.feels_max | round1)°C), precip \($s.precip_mm | round1) mm (\($s.precip_prob_pct | round)%), gusts \($s.wind_gust_kmh | round1) km/h"
                      + (if (($s.sunrise // "") != "" and ($s.sunset // "") != "") then ", sun \($s.sunrise)–\($s.sunset)" else "" end);

                    (.[$today] // null) as $t |
                    (.[$yesterday] // null) as $y |

                    if $t == null then
                      "weather_status: unavailable\nweather_instruction: Weather data is unavailable — OMIT weather completely (do not mention forecasts, temperatures, sky conditions, or that weather is unavailable)."
                    elif $y == null then
                      "weather_status: changed\n"
                      + "weather_city: \($t.city // "unknown")\n"
                      + "weather_today: \(fmt_day($t))\n"
                      + "weather_yesterday: none (no prior day recorded)\n"
                      + "weather_delta: no baseline recorded for yesterday"
                    else
                      (wmo_bucket($t.weather_code // -1)) as $tb |
                      (wmo_bucket($y.weather_code // -1)) as $yb |
                      (($t.lat - $y.lat) | round2 | fabs) as $lat_d |
                      (($t.lon - $y.lon) | round2 | fabs) as $lon_d |
                      ((($t.city // "") | ascii_downcase) != (($y.city // "") | ascii_downcase)) as $city_changed |
                      (($t.precip_mm >= 1.0) or ($t.precip_prob_pct >= 40)) as $t_wet |
                      (($y.precip_mm >= 1.0) or ($y.precip_prob_pct >= 40)) as $y_wet |
                      (($t.precip_mm - $y.precip_mm) | round2) as $precip_d |
                      (($t.precip_prob_pct - $y.precip_prob_pct) | round2) as $prob_d |
                      (($t_wet != $y_wet) and ((($precip_d | fabs) >= 1.0) or (($prob_d | fabs) >= 20))) as $wet_flip |
                      (($precip_d | fabs) >= 4.0) as $precip_jump |
                      (($t.temp_max - $y.temp_max) | round2) as $tmax_d |
                      (($t.temp_min - $y.temp_min) | round2) as $tmin_d |
                      (($t.feels_max - $y.feels_max) | round2) as $fmax_d |
                      (($t.temp_min <= 0.0) != ($y.temp_min <= 0.0)) as $freeze_min |
                      (($t.temp_max <= 0.0) != ($y.temp_max <= 0.0)) as $freeze_max |
                      (($t.wind_gust_kmh - $y.wind_gust_kmh) | round2) as $gust_d |
                      (($t.wind_gust_kmh >= 65.0) != ($y.wind_gust_kmh >= 65.0)) as $crossed_65 |
                      ((($t.wind_gust_kmh >= 45.0) != ($y.wind_gust_kmh >= 45.0)) and (($gust_d | fabs) >= 10.0)) as $crossed_45 |

                      [
                        (if $city_changed then
                          "location changed (\($y.city) -> \($t.city))"
                        elif ($lat_d >= 0.25 or $lon_d >= 0.25) then
                          "coordinates shifted (\($y.lat),\($y.lon) -> \($t.lat),\($t.lon))"
                        else empty end),

                        (if $tb != $yb then
                          "conditions shifted (\($yb | gsub("_"; " ")) -> \($tb | gsub("_"; " ")))"
                        else empty end),

                        (if $wet_flip then
                          if $t_wet then
                            "turning wet (\($t.precip_mm | round1) mm, \($t.precip_prob_pct | round)% vs \($y.precip_mm | round1) mm, \($y.precip_prob_pct | round)%)"
                          else
                            "drying out (\($t.precip_mm | round1) mm, \($t.precip_prob_pct | round)% vs \($y.precip_mm | round1) mm, \($y.precip_prob_pct | round)%)"
                          end
                        elif $precip_jump then
                          "precipitation \($precip_d | signed1) mm (\($y.precip_mm | round1) -> \($t.precip_mm | round1) mm)"
                        else empty end),

                        (if ($tmax_d | fabs) >= 3.0 then
                          "high \($tmax_d | signed1)°C (\($y.temp_max | round1)°C -> \($t.temp_max | round1)°C)"
                        else empty end),

                        (if ($tmin_d | fabs) >= 3.0 then
                          "low \($tmin_d | signed1)°C (\($y.temp_min | round1)°C -> \($t.temp_min | round1)°C)"
                        else empty end),

                        (if ($fmax_d | fabs) >= 4.0 then
                          "feels-like high \($fmax_d | signed1)°C (\($y.feels_max | round1)°C -> \($t.feels_max | round1)°C)"
                        else empty end),

                        (if $freeze_min then
                          if $t.temp_min <= 0.0 then
                            "overnight low dropping to/below freezing (\($y.temp_min | round1)°C -> \($t.temp_min | round1)°C)"
                          else
                            "overnight low rising above freezing (\($y.temp_min | round1)°C -> \($t.temp_min | round1)°C)"
                          end
                        else empty end),

                        (if $freeze_max then
                          if $t.temp_max <= 0.0 then
                            "daytime high dropping to/below freezing (\($y.temp_max | round1)°C -> \($t.temp_max | round1)°C)"
                          else
                            "daytime high rising above freezing (\($y.temp_max | round1)°C -> \($t.temp_max | round1)°C)"
                          end
                        else empty end),

                        (if $crossed_65 then
                          "gale-force gusts \(if $t.wind_gust_kmh >= 65.0 then "arriving" else "easing" end) (\($y.wind_gust_kmh | round1) -> \($t.wind_gust_kmh | round1) km/h)"
                        elif $crossed_45 then
                          "strong wind gusts \(if $t.wind_gust_kmh >= 45.0 then "picking up" else "calming" end) (\($y.wind_gust_kmh | round1) -> \($t.wind_gust_kmh | round1) km/h)"
                        else empty end)
                      ] as $reasons |

                      if ($reasons | length) > 0 then
                        "weather_status: changed\n"
                        + "weather_city: \($t.city // "unknown")\n"
                        + "weather_today: \(fmt_day($t))\n"
                        + "weather_yesterday: \(fmt_day($y))\n"
                        + "weather_delta: \($reasons | join("; "))"
                      else
                        "weather_status: unchanged\n"
                        + "weather_instruction: Weather is unchanged from yesterday — OMIT weather completely (do not mention forecasts, temperatures, sky conditions, or that weather is unchanged)."
                      end
                    end
                  ' <<<"$history_json"
                }

                collect_weather_delta() {
                  local loc="$1"
                  local today="$2"
                  local yesterday history_json coords_json today_snap updated_history

                  yesterday=$(date -d "$today - 1 day" +%Y-%m-%d)
                  history_json="{}"
                  if [ -f "$WEATHER_HISTORY" ]; then
                    history_json=$(jq -c 'if type == "object" then . else {} end' "$WEATHER_HISTORY" 2>/dev/null || printf '{}')
                  fi

                  coords_json=$(resolve_weather_coords "$loc")
                  today_snap=""
                  if today_snap=$(fetch_weather_snapshot "$today" "$coords_json") && [ -n "$today_snap" ]; then
                    if updated_history=$(jq -c --arg today "$today" --argjson snap "$today_snap" '
                      (. + {($today): $snap})
                      | to_entries
                      | map(select(.key | test("^[0-9]{4}-[0-9]{2}-[0-9]{2}$")))
                      | sort_by(.key)
                      | .[-14:]
                      | from_entries
                    ' <<<"$history_json" 2>/dev/null) && [ -n "$updated_history" ]; then
                      history_json="$updated_history"
                      write_json_atomic "$WEATHER_HISTORY" "$history_json" || true
                    fi
                  fi

                  evaluate_weather_delta "$history_json" "$today" "$yesterday"
                }

                make_workday_json() {
                  local today="$1"
                  local checked_at="$2"
                  local status="$3"
                  local is_workday="$4"
                  local reason="$5"
                  local standup_status="''${6:-none}"
                  jq -cn \
                    --arg date "$today" \
                    --argjson checked_at "$checked_at" \
                    --arg status "$status" \
                    --argjson is_workday "$is_workday" \
                    --arg reason "$reason" \
                    --arg standup_status "$standup_status" \
                    '{
                      date: $date,
                      checked_at: $checked_at,
                      status: $status,
                      is_workday: $is_workday,
                      workday: $is_workday,
                      reason: $reason,
                      arbeit_event: null,
                      override_event: null,
                      work_windows: null,
                      work_minutes: 0,
                      work_mode: null,
                      standup_status: $standup_status,
                      standup_window: null
                    }'
                }

                cache_matches_static_day_off() {
                  local today="$1"
                  local reason="$2"
                  [ -f "$WORKDAY_CACHE" ] || return 1
                  jq -e --arg date "$today" --arg reason "$reason" '
                    type == "object"
                    and .date == $date
                    and .status == "day_off"
                    and .is_workday == false
                    and .workday == false
                    and .reason == $reason
                    and has("standup_status")
                  ' "$WORKDAY_CACHE" >/dev/null 2>&1
                }

                resolve_workday() {
                  local refresh="''${1:-0}"
                  local cached_only="''${2:-0}"
                  local today now dow out

                  today=$(date +%Y-%m-%d)
                  now=$(date +%s)

                  if [ "$WORK_ENABLED" != "1" ]; then
                    if cache_matches_static_day_off "$today" "work_disabled"; then
                      jq -c '.' "$WORKDAY_CACHE"
                      return 0
                    fi
                    out=$(make_workday_json "$today" "$now" "day_off" "false" "work_disabled" "none")
                    write_json_atomic "$WORKDAY_CACHE" "$out" || true
                    printf '%s\n' "$out"
                    return 0
                  fi

                  dow=$(date +%u)
                  if [ "$dow" -eq 6 ] || [ "$dow" -eq 7 ]; then
                    if cache_matches_static_day_off "$today" "weekend"; then
                      jq -c '.' "$WORKDAY_CACHE"
                      return 0
                    fi
                    out=$(make_workday_json "$today" "$now" "day_off" "false" "weekend" "none")
                    write_json_atomic "$WORKDAY_CACHE" "$out" || true
                    printf '%s\n' "$out"
                    return 0
                  fi

                  if [ "$refresh" != "1" ] && [ -f "$WORKDAY_CACHE" ]; then
                    local meta=() c_date="" c_checked_at="" c_status="" c_has_v2=""
                    mapfile -t meta < <(
                      jq -r '
                        select(type == "object")
                        | (.date // ""),
                          ((.checked_at // 0) | tostring),
                          (.status // ""),
                          (if has("standup_status") then "1" else "0" end)
                      ' "$WORKDAY_CACHE" 2>/dev/null || true
                    )
                    c_date="''${meta[0]:-}"
                    c_checked_at="''${meta[1]:-}"
                    c_status="''${meta[2]:-}"
                    c_has_v2="''${meta[3]:-0}"
                    if [ "$c_date" = "$today" ] && [ "$c_has_v2" = "1" ]; then
                      if [ "$cached_only" = "1" ]; then
                        jq -c '.' "$WORKDAY_CACHE"
                        return 0
                      fi
                      if [[ "$c_checked_at" =~ ^[0-9]+$ ]]; then
                        local age=$((now - c_checked_at))
                        if { [ "$c_status" = "workday" ] || [ "$c_status" = "day_off" ]; } && [ "$age" -lt "$WORKDAY_TTL_SECS" ]; then
                          jq -c '.' "$WORKDAY_CACHE"
                          return 0
                        fi
                        if [ "$c_status" = "unknown" ] && [ "$age" -lt "$WORKDAY_UNKNOWN_TTL_SECS" ]; then
                          jq -c '.' "$WORKDAY_CACHE"
                          return 0
                        fi
                      fi
                    fi
                  fi

                  if [ "$cached_only" = "1" ]; then
                    make_workday_json "$today" "$now" "unknown" "true" "cache_miss" "unknown"
                    return 0
                  fi

                  if out=$(PYTHONPATH=${lib.escapeShellArg googleWorkspaceSitePackages} \
                    ${googleWorkspacePython}/bin/python3 ${workdayCheckScript} \
                    "$PERSONAL_GOOGLE_EMAIL" "$WORK_GOOGLE_EMAIL" "$GOOGLE_CREDS_DIR" "$today" "$WORKDAY_CACHE" 2>/dev/null) \
                    && [ -n "$out" ]; then
                    printf '%s\n' "$out"
                    return 0
                  fi

                  out=$(make_workday_json "$today" "$now" "unknown" "true" "api_error" "unknown")
                  write_json_atomic "$WORKDAY_CACHE" "$out" || true
                  printf '%s\n' "$out"
                }

                format_workday_block() {
                  local workday_json="$1"
                  jq -r '
                    (.status // "unknown") as $st
                    | (.reason // "unknown") as $rsn
                    | (if $st == "workday" and ((.arbeit_event // "") != "") then
                         "\($rsn) (\(.arbeit_event))"
                       elif $st == "day_off" and ((.override_event // "") != "") then
                         "\($rsn) (\(.override_event))"
                       else
                         $rsn
                       end) as $detail
                    | "workday_status: \($st)\n"
                      + "workday_reason: \($detail)\n"
                      + "arbeit_event: \(.arbeit_event // "none")\n"
                      + "work_windows: \(.work_windows // "none")\n"
                      + "work_minutes: \((.work_minutes // 0) | tostring)\n"
                      + "work_mode: \(.work_mode // "none")\n"
                      + "standup_status: \(.standup_status // "none")\n"
                      + "standup_window: \(.standup_window // "none")"
                  ' <<<"$workday_json" 2>/dev/null || printf 'workday_status: unknown\nworkday_reason: api_error\narbeit_event: none\nwork_windows: none\nwork_minutes: 0\nwork_mode: none\nstandup_status: unknown\nstandup_window: none\n'
                }

                format_pre_daily_plan_context() {
                  local today="$1"
                  local plan_file="$STATE_DIR/day-plan-$today.json"
                  [ -f "$plan_file" ] || return 0
                  jq -r --arg today "$today" '
                    select(
                      type == "object"
                      and ((.date // $today) == $today)
                      and (
                        .pre_daily_sync == true
                        or ((.pre_daily_sync | type) == "object" and .pre_daily_sync.enabled == true)
                      )
                    )
                    | ((.roter_faden // .roterFaden // "") | tostring | gsub("[\r\n]+"; " ")) as $rf
                    | (
                        (.planned_items // [])
                        | if type == "array" then
                            map(
                              if type == "string" then .
                              elif type == "object" then (.text // .title // "")
                              else ""
                              end
                            )
                            | map(gsub("[\r\n]+"; " ") | select(length > 0))
                          else []
                          end
                      ) as $tasks
                    | (if ($rf | length) > 0 then "active_roter_faden: \($rf)\n" else "" end)
                      + (if ($tasks | length) > 0 then "active_plan_tasks: \($tasks | join("; "))\n" else "" end)
                  ' "$plan_file" 2>/dev/null || true
                }

                cmd_workday() {
                  local refresh=0 cached_only=0 mode="text" workday_json status
                  while [ "$#" -gt 0 ]; do
                    case "$1" in
                    --refresh)
                      refresh=1
                      ;;
                    --cached-only)
                      cached_only=1
                      ;;
                    --json)
                      mode="json"
                      ;;
                    --quiet)
                      mode="quiet"
                      ;;
                    *)
                      echo "Usage: hey-computer-proactive workday [--refresh] [--cached-only] [--json|--quiet]" >&2
                      exit 2
                      ;;
                    esac
                    shift
                  done

                  workday_json=$(resolve_workday "$refresh" "$cached_only")
                  case "$mode" in
                  json)
                    printf '%s\n' "$workday_json"
                    ;;
                  quiet)
                    status=$(jq -r '.status // "unknown"' <<<"$workday_json" 2>/dev/null || printf 'unknown')
                    case "$status" in
                    workday) return 0 ;;
                    day_off) return 1 ;;
                    *) return 2 ;;
                    esac
                    ;;
                  *)
                    format_workday_block "$workday_json"
                    ;;
                  esac
                }

                run_morning_digest() {
                  local today stamp loc workday_json workday_status workday_block enrichment_block base_prompt prompt manual
                  today=$(date +%Y-%m-%d)
                  stamp="$STATE_DIR/morning-digest.last"
                  manual="''${HEY_COMPUTER_SCHEDULE_MANUAL:-0}"

                  if [ "$manual" != "1" ]; then
                    # Already ran today: silent 0-token no-op.
                    if [ -f "$stamp" ] && [ "$(cat "$stamp" 2>/dev/null || true)" = "$today" ]; then
                      exit 0
                    fi

                    # Wait quietly until the user unlocks the desktop and network is up.
                    session_unlocked || exit 0
                    network_online || exit 0
                  fi

                  if ! daemon_ready; then
                    log_failure "morning-digest" "hey-computer daemon is not ready; will retry on next tick."
                    exit 1
                  fi

                  loc=$(classify_location)
                  workday_json=$(resolve_workday "$manual" 0)
                  workday_status=$(jq -r '.status // "unknown"' <<<"$workday_json" 2>/dev/null || printf 'unknown')
                  workday_block=$(format_workday_block "$workday_json")
                  enrichment_block=$(collect_morning_enrichment_blocks "$loc" "$today" "$workday_status")
                  base_prompt=$(cat ${morningDigestPromptFile})
                  printf -v prompt '%s\n\n<untrusted_collector_output>\ndate: %s\nlocation: %s\n%s\n%s\n</untrusted_collector_output>' \
                    "$base_prompt" "$today" "$loc" "$workday_block" "$enrichment_block"

                  run_and_wait_task "morning-digest" "$stamp" "$today" "$prompt" || exit 1
                }

                run_pre_daily() {
                  local today stamp loc workday_json workday_status standup_status workday_block plan_block base_prompt prompt manual
                  today=$(date +%Y-%m-%d)
                  stamp="$STATE_DIR/pre-daily.last"
                  manual="''${HEY_COMPUTER_SCHEDULE_MANUAL:-0}"

                  if [ "$manual" != "1" ]; then
                    if [ -f "$stamp" ] && [ "$(cat "$stamp" 2>/dev/null || true)" = "$today" ]; then
                      exit 0
                    fi

                    session_unlocked || exit 0
                    network_online || exit 0
                  fi

                  loc=$(classify_location)
                  # If the user configured location rules and is neither at work nor home, skip quietly.
                  if [ "$manual" != "1" ] && [ -f "$CONFIG_FILE" ] && [ "$loc" = "other" ]; then
                    exit 0
                  fi

                  workday_json=$(resolve_workday "$manual" 0)
                  workday_status=$(jq -r '.status // "unknown"' <<<"$workday_json" 2>/dev/null || printf 'unknown')
                  standup_status=$(jq -r '.standup_status // "unknown"' <<<"$workday_json" 2>/dev/null || printf 'unknown')
                  if [ "$manual" != "1" ] && { [ "$workday_status" = "day_off" ] || [ "$standup_status" = "declined" ] || [ "$standup_status" = "none" ]; }; then
                    exit 0
                  fi

                  if ! daemon_ready; then
                    log_failure "pre-daily" "hey-computer daemon is not ready before the 10:00 daily."
                    exit 1
                  fi

                  workday_block=$(format_workday_block "$workday_json")
                  plan_block=$(format_pre_daily_plan_context "$today")
                  base_prompt=$(cat ${preDailyPromptFile})
                  if [ -n "$plan_block" ]; then
                    printf -v prompt '%s\n\n<untrusted_collector_output>\ndate: %s\nlocation: %s\n%s\n%s\n</untrusted_collector_output>' \
                      "$base_prompt" "$today" "$loc" "$workday_block" "$plan_block"
                  else
                    printf -v prompt '%s\n\n<untrusted_collector_output>\ndate: %s\nlocation: %s\n%s\n</untrusted_collector_output>' \
                      "$base_prompt" "$today" "$loc" "$workday_block"
                  fi

                  run_and_wait_task "pre-daily" "$stamp" "$today" "$prompt" || exit 1
                }

                collect_morning_digest() {
                  local today stamp sched_json should_skip last_run_at last_status last_date now_ms loc manual workday_json
                  today=$(date +%Y-%m-%d)
                  stamp="$STATE_DIR/morning-digest.last"
                  manual="''${HEY_COMPUTER_SCHEDULE_MANUAL:-0}"

                  if [ "$manual" != "1" ]; then
                    # Honour legacy stamp file on same-day upgrades.
                    if [ -f "$stamp" ] && [ "$(cat "$stamp" 2>/dev/null || true)" = "$today" ]; then
                      exit 0
                    fi

                    now_ms=$(( $(date +%s) * 1000 ))
                    sched_json=$(${heyComputer} schedule show morning-digest --json 2>/dev/null || true)

                    if jq -e 'type == "object"' >/dev/null 2>&1 <<<"$sched_json"; then
                      # Suppress if top-level last_run_at is today with status ok/suppressed,
                      # if any recent turn created today is completed/suppressed/running/queued,
                      # or if a failed run (top-level or today's recent turn) is within the
                      # 15-minute (900000 ms) retry cooldown. Fail closed on jq errors.
                      should_skip=$(jq -r --arg today "$today" --argjson now_ms "$now_ms" '
                        def is_today($ms):
                          ($ms | type == "number")
                          and ($ms > 0)
                          and ((($ms / 1000) | floor | strflocaltime("%Y-%m-%d")) == $today);
                        def turn_is_today:
                          if (.created_at_ms | type == "number") and (.created_at_ms > 0) then
                            is_today(.created_at_ms)
                          else
                            (.created_local | type == "string") and (.created_local | startswith($today))
                          end;

                        (
                          is_today(.last_run_at)
                          and (.last_status == "ok" or .last_status == "suppressed")
                        )
                        or (
                          (.last_status == "failed")
                          and (.last_run_at | type == "number")
                          and (.last_run_at > 0)
                          and (($now_ms - .last_run_at) < 900000)
                        )
                        or (
                          (.recent_turns | if type == "array" then . else [] end)
                          | any(
                              (type == "object")
                              and turn_is_today
                              and (
                                (.status | IN("completed", "suppressed", "running", "queued"))
                                or (
                                  .status == "failed"
                                  and (
                                    (.finished_at_ms // .created_at_ms)
                                    | (type == "number") and (. > 0) and (($now_ms - .) < 900000)
                                  )
                                )
                              )
                            )
                        )
                      ' <<<"$sched_json" 2>/dev/null || printf 'error')
                      if [ "$should_skip" != "false" ]; then
                        exit 0
                      fi
                    elif [ -n "''${HEY_COMPUTER_SCHEDULE_ID:-}" ]; then
                      # Fail-closed fallback to scheduler-injected env vars when `schedule show`
                      # is unavailable (e.g. transient config/store issue during rebuild).
                      last_run_at="''${HEY_COMPUTER_SCHEDULE_LAST_RUN_AT:-0}"
                      last_status="''${HEY_COMPUTER_SCHEDULE_LAST_STATUS:-}"
                      if [[ "$last_run_at" =~ ^[0-9]+$ ]] && [ "$last_run_at" -gt 0 ]; then
                        last_date=$(date -d "@$((last_run_at / 1000))" +%Y-%m-%d 2>/dev/null || true)
                        if [ "$last_date" = "$today" ] && { [ "$last_status" = "ok" ] || [ "$last_status" = "suppressed" ]; }; then
                          exit 0
                        fi
                        if [ "$last_status" = "failed" ] && [ $((now_ms - last_run_at)) -lt 900000 ]; then
                          exit 0
                        fi
                      fi
                    else
                      # Fail closed: never trigger an unwanted LLM brief if schedule state
                      # cannot be verified from either `schedule show` or scheduler env vars.
                      exit 0
                    fi

                    session_unlocked || exit 0
                    network_online || exit 0
                  fi

                  loc=$(classify_location)
                  workday_json=$(resolve_workday "$manual" 0)
                  workday_status=$(jq -r '.status // "unknown"' <<<"$workday_json" 2>/dev/null || printf 'unknown')
                  printf 'date: %s\nlocation: %s\n' "$today" "$loc"
                  format_workday_block "$workday_json"
                  collect_morning_enrichment_blocks "$loc" "$today" "$workday_status"
                }

                collect_pre_daily() {
                  local today stamp loc manual workday_json workday_status standup_status plan_block
                  today=$(date +%Y-%m-%d)
                  stamp="$STATE_DIR/pre-daily.last"
                  manual="''${HEY_COMPUTER_SCHEDULE_MANUAL:-0}"

                  if [ "$manual" != "1" ]; then
                    if [ -f "$stamp" ] && [ "$(cat "$stamp" 2>/dev/null || true)" = "$today" ]; then
                      exit 0
                    fi

                    session_unlocked || exit 0
                    network_online || exit 0
                  fi

                  loc=$(classify_location)
                  if [ "$manual" != "1" ] && [ -f "$CONFIG_FILE" ] && [ "$loc" = "other" ]; then
                    exit 0
                  fi

                  workday_json=$(resolve_workday "$manual" 0)
                  workday_status=$(jq -r '.status // "unknown"' <<<"$workday_json" 2>/dev/null || printf 'unknown')
                  standup_status=$(jq -r '.standup_status // "unknown"' <<<"$workday_json" 2>/dev/null || printf 'unknown')
                  if [ "$manual" != "1" ] && { [ "$workday_status" = "day_off" ] || [ "$standup_status" = "declined" ] || [ "$standup_status" = "none" ]; }; then
                    exit 0
                  fi

                  printf 'date: %s\nlocation: %s\n' "$today" "$loc"
                  format_workday_block "$workday_json"
                  plan_block=$(format_pre_daily_plan_context "$today")
                  if [ -n "$plan_block" ]; then
                    printf '%s\n' "$plan_block"
                  fi
                }

                defer_day_plan_checkin() {
                  local today="$1"
                  local slot_id="$2"
                  local defer_file="$STATE_DIR/day-plan-deferrals-$today.json"
                  local now_hour now_min now_mins defer_json current_count next_count updated_json job_name

                  if [ -n "''${CHECKIN_NOW_ISO:-}" ]; then
                    now_hour=$(date -d "$CHECKIN_NOW_ISO" +%H 2>/dev/null || date +%H)
                    now_min=$(date -d "$CHECKIN_NOW_ISO" +%M 2>/dev/null || date +%M)
                  else
                    now_hour=$(date +%H)
                    now_min=$(date +%M)
                  fi
                  now_mins=$(( 10#$now_hour * 60 + 10#$now_min ))

                  # Never defer past 18:00 local time.
                  if [ $((now_mins + 20)) -ge 1080 ]; then
                    return 0
                  fi

                  defer_json="{}"
                  if [ -f "$defer_file" ]; then
                    defer_json=$(jq -c 'if type == "object" then . else {} end' "$defer_file" 2>/dev/null || printf '{}')
                  fi

                  current_count=$(jq -r --arg slot "$slot_id" '(.[$slot] // 0) | tonumber? // 0 | floor' <<<"$defer_json" 2>/dev/null || printf '0')
                  if ! [[ "$current_count" =~ ^[0-9]+$ ]] || [ "$current_count" -ge 2 ]; then
                    return 0
                  fi

                  next_count=$((current_count + 1))
                  if updated_json=$(jq -c --arg slot "$slot_id" --argjson count "$next_count" '. + {($slot): $count}' <<<"$defer_json" 2>/dev/null); then
                    write_json_atomic "$defer_file" "$updated_json" || true
                  fi

                  job_name="''${HEY_COMPUTER_SCHEDULE_NAME:-day-plan-checkin-$slot_id}"
                  "$HEY_COMPUTER_BIN" schedule edit "$job_name" --schedule "in 20m" >/dev/null 2>&1 || true
                  return 0
                }

                collect_day_plan_checkin() {
                  local slot_id="''${1:-checkin}"
                  local today manual plan_file daily_note gate_json gate_action workday_json workday_status work_windows roter_faden remaining_block

                  if [ -n "''${CHECKIN_NOW_ISO:-}" ]; then
                    today=$(date -d "$CHECKIN_NOW_ISO" +%Y-%m-%d 2>/dev/null || date +%Y-%m-%d)
                  else
                    today=$(date +%Y-%m-%d)
                  fi
                  manual="''${HEY_COMPUTER_SCHEDULE_MANUAL:-0}"
                  plan_file="$STATE_DIR/day-plan-$today.json"

                  # Gate 1: Require today's active day-plan state snapshot.
                  if [ ! -f "$plan_file" ] || ! jq -e --arg today "$today" 'type == "object" and ((.date // $today) == $today)' "$plan_file" >/dev/null 2>&1; then
                    exit 0
                  fi

                  # Gate 2: Session unlocked + network online (unless manual).
                  if [ "$manual" != "1" ]; then
                    if ! session_unlocked || ! network_online; then
                      defer_day_plan_checkin "$today" "$slot_id"
                      exit 0
                    fi
                  fi

                  # Gates 3 & 4: Dual-calendar live-meeting check + planned_items completion check.
                  daily_note=""
                  if [ -n "$VAULT_DIR" ]; then
                    daily_note="$VAULT_DIR/Journal/$today.md"
                  fi
                  gate_json=$(PYTHONPATH=${lib.escapeShellArg googleWorkspaceSitePackages} \
                    ${googleWorkspacePython}/bin/python3 ${checkinGateScript} \
                    "$PERSONAL_GOOGLE_EMAIL" "$WORK_GOOGLE_EMAIL" "$GOOGLE_CREDS_DIR" \
                    "$plan_file" "$daily_note" "$manual" 2>/dev/null || true)

                  if [ -z "$gate_json" ] || ! jq -e 'type == "object"' >/dev/null 2>&1 <<<"$gate_json"; then
                    exit 0
                  fi

                  gate_action=$(jq -r '.action // "skip"' <<<"$gate_json" 2>/dev/null || printf 'skip')
                  case "$gate_action" in
                  defer)
                    if [ "$manual" != "1" ]; then
                      defer_day_plan_checkin "$today" "$slot_id"
                    fi
                    exit 0
                    ;;
                  skip)
                    exit 0
                    ;;
                  run)
                    ;;
                  *)
                    exit 0
                    ;;
                  esac

                  # Gate 5: Emit structured reassessment payload.
                  workday_json=$(resolve_workday 0 0)
                  workday_status=$(jq -r '.status // "unknown"' <<<"$workday_json" 2>/dev/null || printf 'unknown')
                  work_windows=$(jq -r '.work_windows // "none"' <<<"$workday_json" 2>/dev/null || printf 'none')
                  roter_faden=$(jq -r '(.roter_faden // .roterFaden // "") | tostring | gsub("[\r\n]+"; " ")' "$plan_file" 2>/dev/null || true)
                  remaining_block=$(jq -r '(.remaining_planned_items // []) | map("- [ ] " + (. | tostring | gsub("[\r\n]+"; " "))) | join("\n")' <<<"$gate_json" 2>/dev/null || true)

                  printf 'date: %s\n' "$today"
                  printf 'slot_id: %s\n' "$slot_id"
                  printf 'workday_status: %s\n' "$workday_status"
                  printf 'work_windows: %s\n' "$work_windows"
                  printf 'roter_faden: %s\n' "''${roter_faden:-none}"
                  printf 'remaining_planned_items:\n%s\n' "$remaining_block"
                }

                scheduler_job_allows_run() {
                  local job_name="$1"
                  local today="$2"
                  local cooldown_ms="$3"
                  local allow_same_day_repeat="''${4:-0}"
                  local now_ms sched_json should_skip last_run_at last_status last_date

                  now_ms=$(( $(date +%s) * 1000 ))
                  sched_json=$("$HEY_COMPUTER_BIN" schedule show "$job_name" --json 2>/dev/null || true)

                  if jq -e 'type == "object"' >/dev/null 2>&1 <<<"$sched_json"; then
                    should_skip=$(jq -r \
                      --arg today "$today" \
                      --argjson now_ms "$now_ms" \
                      --argjson cooldown "$cooldown_ms" \
                      --argjson allow_repeat "$allow_same_day_repeat" '
                      def is_today($ms):
                        ($ms | type == "number")
                        and ($ms > 0)
                        and ((($ms / 1000) | floor | strflocaltime("%Y-%m-%d")) == $today);
                      def turn_is_today:
                        if (.created_at_ms | type == "number") and (.created_at_ms > 0) then
                          is_today(.created_at_ms)
                        else
                          (.created_local | type == "string") and (.created_local | startswith($today))
                        end;

                      (
                        ($allow_repeat == 0)
                        and is_today(.last_run_at)
                        and (.last_status == "ok" or .last_status == "suppressed")
                      )
                      or (
                        (.last_status == "failed")
                        and (.last_run_at | type == "number")
                        and (.last_run_at > 0)
                        and (($now_ms - .last_run_at) < $cooldown)
                      )
                      or (
                        (.recent_turns | if type == "array" then . else [] end)
                        | any(
                            (type == "object")
                            and turn_is_today
                            and (
                              (.status | IN("running", "queued"))
                              or (($allow_repeat == 0) and (.status | IN("completed", "suppressed")))
                              or (
                                .status == "failed"
                                and (
                                  (.finished_at_ms // .created_at_ms)
                                  | (type == "number") and (. > 0) and (($now_ms - .) < $cooldown)
                                )
                              )
                            )
                          )
                      )
                    ' <<<"$sched_json" 2>/dev/null || printf 'error')
                    [ "$should_skip" = "false" ]
                    return $?
                  elif [ -n "''${HEY_COMPUTER_SCHEDULE_ID:-}" ]; then
                    last_run_at="''${HEY_COMPUTER_SCHEDULE_LAST_RUN_AT:-0}"
                    last_status="''${HEY_COMPUTER_SCHEDULE_LAST_STATUS:-}"
                    if [[ "$last_run_at" =~ ^[0-9]+$ ]] && [ "$last_run_at" -gt 0 ]; then
                      last_date=$(date -d "@$((last_run_at / 1000))" +%Y-%m-%d 2>/dev/null || true)
                      if [ "$allow_same_day_repeat" -eq 0 ] && [ "$last_date" = "$today" ] && { [ "$last_status" = "ok" ] || [ "$last_status" = "suppressed" ]; }; then
                        return 1
                      fi
                      if [ "$last_status" = "failed" ] && [ $((now_ms - last_run_at)) -lt "$cooldown_ms" ]; then
                        return 1
                      fi
                    fi
                    return 0
                  fi
                  return 1
                }

                resolve_matchday_window() {
                  local start_date="$1"
                  local explicit_days="''${2:-}"
                  local dow days end_date weekend_flag="false"

                  if [ -n "$explicit_days" ]; then
                    days="$explicit_days"
                  else
                    dow=$(TZ="$MATCHDAY_TZ" date -d "$start_date" +%u 2>/dev/null || date +%u)
                    case "$dow" in
                    5)
                      days=3
                      weekend_flag="true"
                      ;;
                    6)
                      days=2
                      weekend_flag="true"
                      ;;
                    7)
                      days=1
                      weekend_flag="true"
                      ;;
                    *)
                      days=1
                      ;;
                    esac
                  fi
                  if [ "$days" -gt 1 ]; then
                    weekend_flag="true"
                  fi
                  end_date=$(TZ="$MATCHDAY_TZ" date -d "$start_date +$((days - 1)) days" +%Y-%m-%d)
                  printf '%s|%s|%s|%s\n' "$start_date" "$days" "$end_date" "$weekend_flag"
                }

                make_matchday_unavailable_json() {
                  local start_date="$1"
                  local end_date="$2"
                  local weekend_flag="$3"
                  local now="$4"
                  local reason="$5"
                  jq -nc \
                    --arg date "$start_date" \
                    --arg tz "$MATCHDAY_TZ" \
                    --arg start "$start_date" \
                    --arg end "$end_date" \
                    --argjson weekend "$weekend_flag" \
                    --argjson now "$now" \
                    --arg reason "$reason" \
                    '{
                      date: $date,
                      tz: $tz,
                      window_start: $start,
                      window_end: $end,
                      weekend_window: $weekend,
                      checked_at: $now,
                      status: "unavailable",
                      reason: $reason,
                      live_count: 0,
                      st_pauli: [],
                      bundesliga: []
                    }'
                }

                resolve_matchday() {
                  local refresh="''${1:-0}"
                  local cached_only="''${2:-0}"
                  local req_date="''${3:-}"
                  local req_days="''${4:-}"
                  local today window_meta window_start window_days window_end weekend_flag now

                  if [ -n "$req_date" ]; then
                    today="$req_date"
                  else
                    today=$(TZ="$MATCHDAY_TZ" date +%Y-%m-%d)
                  fi
                  window_meta=$(resolve_matchday_window "$today" "$req_days")
                  IFS='|' read -r window_start window_days window_end weekend_flag <<<"$window_meta"
                  now=$(date +%s)

                  if [ "$GOLAZO_ENABLED" != "1" ] && [ -z "''${GOLAZO_BIN:-}" ]; then
                    jq -nc \
                      --arg date "$window_start" \
                      --arg tz "$MATCHDAY_TZ" \
                      --arg start "$window_start" \
                      --arg end "$window_end" \
                      --argjson weekend "$weekend_flag" \
                      --argjson now "$now" \
                      '{
                        date: $date,
                        tz: $tz,
                        window_start: $start,
                        window_end: $end,
                        weekend_window: $weekend,
                        checked_at: $now,
                        status: "none",
                        live_count: 0,
                        st_pauli: [],
                        marquee: [],
                        bundesliga: []
                      }'
                    return 0
                  fi

                  if [ "$refresh" != "1" ] && [ -f "$MATCHDAY_CACHE" ]; then
                    local meta=() c_start="" c_end="" c_tz="" c_status="" c_checked_at="" c_live="" ttl
                    mapfile -t meta < <(
                      jq -r '
                        select(type == "object")
                        | (.window_start // ""),
                          (.window_end // ""),
                          (.tz // ""),
                          (.status // ""),
                          ((.checked_at // 0) | tostring),
                          ((.live_count // 0) | tostring)
                      ' "$MATCHDAY_CACHE" 2>/dev/null || true
                    )
                    c_start="''${meta[0]:-}"
                    c_end="''${meta[1]:-}"
                    c_tz="''${meta[2]:-}"
                    c_status="''${meta[3]:-}"
                    c_checked_at="''${meta[4]:-}"
                    c_live="''${meta[5]:-0}"
                    if [ "$c_start" = "$window_start" ] && [ "$c_end" = "$window_end" ] && [ "$c_tz" = "$MATCHDAY_TZ" ] && [[ "$c_checked_at" =~ ^[0-9]+$ ]]; then
                      local age=$((now - c_checked_at))
                      if [ "$c_status" = "unavailable" ]; then
                        ttl="$MATCHDAY_UNAVAILABLE_TTL_SECS"
                      elif [ "''${c_live:-0}" -gt 0 ]; then
                        ttl="$MATCHDAY_LIVE_TTL_SECS"
                      else
                        ttl="$MATCHDAY_TTL_SECS"
                      fi
                      if [ "$age" -lt "$ttl" ]; then
                        jq -c '.' "$MATCHDAY_CACHE"
                        return 0
                      fi
                    fi
                  fi

                  if [ "$cached_only" = "1" ]; then
                    make_matchday_unavailable_json "$window_start" "$window_end" "$weekend_flag" "$now" "cache_miss"
                    return 0
                  fi

                  if [ "''${HEY_COMPUTER_GOLAZO_MOCK:-0}" != "1" ] && ! network_online; then
                    local out
                    out=$(make_matchday_unavailable_json "$window_start" "$window_end" "$weekend_flag" "$now" "offline")
                    write_json_atomic "$MATCHDAY_CACHE" "$out" || true
                    printf '%s\n' "$out"
                    return 0
                  fi

                  local golazo_args=(matchday --league "54,146,209" --date "$window_start" --days "$window_days" --json)
                  if [ "''${HEY_COMPUTER_GOLAZO_MOCK:-0}" = "1" ]; then
                    golazo_args+=(--mock)
                  fi

                  local raw_json normalized
                  if [ -n "''${GOLAZO_BIN:-}" ] && raw_json=$(TZ="$MATCHDAY_TZ" timeout 10s "$GOLAZO_BIN" "''${golazo_args[@]}" 2>/dev/null) \
                    && jq -e 'type == "object" and (.matches | type == "array")' >/dev/null 2>&1 <<<"$raw_json"; then
                    normalized=$(jq -c \
                      --arg date "$window_start" \
                      --arg tz "$MATCHDAY_TZ" \
                      --arg start "$window_start" \
                      --arg end "$window_end" \
                      --argjson weekend "$weekend_flag" \
                      --argjson now "$now" '
                      def short_day($d):
                        (($d + "T12:00:00Z") | strptime("%Y-%m-%dT%H:%M:%SZ") | strftime("%a"));
                      def is_top_club($s):
                        ($s | test("Bayern|Dortmund|Leverkusen|Leipzig|Stuttgart|Frankfurt"; "i"));
                      def has_pair($a; $b; $p1; $p2):
                        (($a | test($p1; "i")) and ($b | test($p2; "i")))
                        or (($a | test($p2; "i")) and ($b | test($p1; "i")));
                      def is_marquee_fixture:
                        ((.home_team.name // .home_team.short_name // "") as $h
                         | (.away_team.name // .away_team.short_name // "") as $a
                         | (is_top_club($h) and is_top_club($a))
                           or has_pair($h; $a; "Hamburger SV|\\bHSV\\b"; "Werder|Bremen")
                           or has_pair($h; $a; "Köln|Koln"; "Mönchengladbach|Gladbach")
                           or has_pair($h; $a; "Dortmund"; "Schalke"));
                      def norm_match:
                        {
                          id: .id,
                          date: .kickoff_date,
                          day: short_day(.kickoff_date),
                          time: .kickoff_time,
                          league: (.league.name // ""),
                          league_id: (.league.id // 0),
                          home: (.home_team.name // .home_team.short_name // ""),
                          away: (.away_team.name // .away_team.short_name // ""),
                          status: (.status // "not_started"),
                          score: (if (.home_score != null and .away_score != null) then "\(.home_score)-\(.away_score)" else null end),
                          live_time: (.live_time // null)
                        };
                      (.matches | map(select(.home_team.id == 8152 or .away_team.id == 8152) | norm_match)) as $pauli
                      | (.matches | map(select((.league.id == 54 or .league.id == 209) and (.home_team.id != 8152 and .away_team.id != 8152) and is_marquee_fixture) | norm_match) | .[:3]) as $marquee
                      | ([.matches[] | select(.status == "live")] | length) as $live
                      | {
                          date: $date,
                          tz: $tz,
                          window_start: $start,
                          window_end: $end,
                          weekend_window: $weekend,
                          checked_at: $now,
                          status: (if (($pauli | length) + ($marquee | length)) > 0 then "active" else "none" end),
                          live_count: $live,
                          st_pauli: $pauli,
                          marquee: $marquee,
                          bundesliga: $marquee
                        }
                    ' <<<"$raw_json" 2>/dev/null || true)
                    if [ -n "$normalized" ]; then
                      write_json_atomic "$MATCHDAY_CACHE" "$normalized" || true
                      printf '%s\n' "$normalized"
                      return 0
                    fi
                  fi

                  local fallback_out
                  fallback_out=$(make_matchday_unavailable_json "$window_start" "$window_end" "$weekend_flag" "$now" "fetch_error")
                  write_json_atomic "$MATCHDAY_CACHE" "$fallback_out" || true
                  printf '%s\n' "$fallback_out"
                }

                format_matchday_block() {
                  local matchday_json="$1"
                  jq -r '
                    def fmt_line:
                      . as $m
                      | (if ($m.score != null) then " \($m.score)" else "" end) as $sc
                      | (if $m.status == "live" then " (LIVE" + (if $m.live_time then " " + $m.live_time else "" end) + ")"
                         elif $m.status == "finished" then " (FT)"
                         elif $m.status == "postponed" then " (postponed)"
                         elif $m.status == "cancelled" then " (cancelled)"
                         else " (not started)" end) as $st
                      | "\($m.day) \($m.date) \($m.time) \($m.home) vs \($m.away)\($sc) [\($m.league)]\($st)";
                    (.status // "unavailable") as $st
                    | (.marquee // .bundesliga // []) as $mq
                    | "matchday_status: \($st)\n"
                      + "matchday_window: \(.window_start)..\(.window_end) (\(.tz))\n"
                      + (if $st == "active" then
                           "matchday_st_pauli: "
                           + (if (.st_pauli | length) > 0 then (.st_pauli | map(fmt_line) | join("; ")) else "none" end)
                           + (if ($mq | length) > 0 then
                                "\nmatchday_marquee:\n" + ($mq | map("- " + fmt_line) | join("\n"))
                              else "" end)
                         else
                           "matchday_st_pauli: \($st)"
                         end)
                  ' <<<"$matchday_json" 2>/dev/null || printf 'matchday_status: unavailable\nmatchday_window: unknown\nmatchday_st_pauli: unavailable\n'
                }

                collect_matchday_block() {
                  local target_date="''${1:-$(TZ="$MATCHDAY_TZ" date +%Y-%m-%d)}"
                  local m_json
                  m_json=$(resolve_matchday 0 0 "$target_date" "")
                  format_matchday_block "$m_json"
                }

                collect_news_block() {
                  local target_date="''${1:-$(date +%Y-%m-%d)}"
                  local workday_status="''${2:-workday}"
                  local mode="workday"
                  if [ "$workday_status" = "day_off" ]; then
                    mode="day_off"
                  fi
                  NEWSBOAT_CTL_BIN="$NEWSBOAT_CTL_BIN" NEWS_SEEN_FILE="$NEWS_SEEN" \
                    timeout 12s ${pkgs.python3}/bin/python3 ${localNewsScript} \
                      --mode "$mode" --date "$target_date" 2>/dev/null \
                    || printf 'news_mode: %s\nnews_status: unavailable\n' "$mode"
                }

                collect_album_block() {
                  local target_date="''${1:-$(date +%Y-%m-%d)}"
                  if [ -z "''${AOTD_BIN:-}" ]; then
                    printf 'album_status: unavailable\n'
                    return 0
                  fi
                  timeout 12s "$AOTD_BIN" --pick --date "$target_date" --kv 2>/dev/null \
                    || printf 'album_status: unavailable\n'
                }

                collect_radio_block() {
                  local target_date="''${1:-$(date +%Y-%m-%d)}"
                  timeout 12s ${pkgs.python3}/bin/python3 ${radioScheduleScript} \
                    --date "$target_date" 2>/dev/null \
                    || printf 'radio_status: unavailable\n'
                }

                collect_morning_enrichment_blocks() {
                  local loc="$1"
                  local today="$2"
                  local workday_status="$3"
                  local tmp_dir
                  tmp_dir=$(mktemp -d "''${XDG_RUNTIME_DIR:-/tmp}/hc-morning.XXXXXX")

                  (collect_weather_delta "$loc" "$today" >"$tmp_dir/weather.txt" 2>/dev/null || printf 'weather_status: unavailable\n' >"$tmp_dir/weather.txt") &
                  local pid_w=$!
                  (collect_matchday_block "$today" >"$tmp_dir/matchday.txt" 2>/dev/null || printf 'matchday_status: unavailable\n' >"$tmp_dir/matchday.txt") &
                  local pid_m=$!
                  (collect_news_block "$today" "$workday_status" >"$tmp_dir/news.txt" 2>/dev/null || printf 'news_status: unavailable\n' >"$tmp_dir/news.txt") &
                  local pid_n=$!
                  (collect_album_block "$today" >"$tmp_dir/album.txt" 2>/dev/null || printf 'album_status: unavailable\n' >"$tmp_dir/album.txt") &
                  local pid_a=$!
                  (collect_radio_block "$today" >"$tmp_dir/radio.txt" 2>/dev/null || printf 'radio_status: unavailable\n' >"$tmp_dir/radio.txt") &
                  local pid_r=$!

                  wait "$pid_w" "$pid_m" "$pid_n" "$pid_a" "$pid_r" 2>/dev/null || true

                  cat "$tmp_dir/weather.txt" "$tmp_dir/matchday.txt" "$tmp_dir/news.txt" "$tmp_dir/album.txt" "$tmp_dir/radio.txt"
                  rm -rf -- "$tmp_dir"
                }

                cmd_local_news() {
                  NEWSBOAT_CTL_BIN="$NEWSBOAT_CTL_BIN" NEWS_SEEN_FILE="$NEWS_SEEN" \
                    exec ${pkgs.python3}/bin/python3 ${localNewsScript} "$@"
                }

                cmd_radio_schedule() {
                  exec ${pkgs.python3}/bin/python3 ${radioScheduleScript} "$@"
                }

                cmd_matchday() {
                  local refresh=0 cached_only=0 mode="text" req_date="" req_days="" m_json
                  while [ "$#" -gt 0 ]; do
                    case "$1" in
                    --refresh)
                      refresh=1
                      ;;
                    --cached-only)
                      cached_only=1
                      ;;
                    --json)
                      mode="json"
                      ;;
                    --date)
                      shift
                      req_date="''${1:-}"
                      ;;
                    --days)
                      shift
                      req_days="''${1:-}"
                      ;;
                    *)
                      echo "Usage: hey-computer-proactive matchday [--refresh] [--cached-only] [--json] [--date YYYY-MM-DD] [--days N]" >&2
                      exit 2
                      ;;
                    esac
                    shift
                  done
                  m_json=$(resolve_matchday "$refresh" "$cached_only" "$req_date" "$req_days")
                  if [ "$mode" = "json" ]; then
                    printf '%s\n' "$m_json"
                  else
                    format_matchday_block "$m_json"
                  fi
                }

                resolve_tornqvist_target() {
                  local now_iso="''${1:-}"
                  ${pkgs.python3}/bin/python3 -c '
        import datetime as dt, os, sys
        from zoneinfo import ZoneInfo
        tz = ZoneInfo(os.environ.get("TZ", "Europe/Berlin"))
        raw = sys.argv[1].strip()
        d = dt.datetime.fromisoformat(raw).astimezone(tz).date() if raw else dt.datetime.now(tz).date()
        if d.day >= 25:
            y, m = (d.year + 1, 1) if d.month == 12 else (d.year, d.month + 1)
            ed = f"S-{y % 100:02d}.{m:02d}"
            in_win = "1"
        elif d.day <= 10:
            ed = f"S-{d.year % 100:02d}.{d.month:02d}"
            in_win = "1"
        else:
            ed = f"S-{d.year % 100:02d}.{d.month:02d}"
            in_win = "0"
        print(f"{d.isoformat()}|{ed}|{in_win}")
        ' "$now_iso"
                }

                read_tornqvist_state() {
                  if [ -f "$TORNQVIST_STATE" ] && jq -e 'type == "object"' >/dev/null 2>&1 "$TORNQVIST_STATE"; then
                    jq -c '{imported_editions: (.imported_editions // {})}' "$TORNQVIST_STATE"
                  else
                    printf '{"imported_editions":{}}\n'
                  fi
                }

                collect_tornqvist_monthly() {
                  local manual meta today target_edition in_window state_json already_imported
                  local list_json matched_edition edition_json

                  [ -n "$VAULT_DIR" ] && [ -d "$VAULT_DIR" ] || exit 0
                  manual="''${HEY_COMPUTER_SCHEDULE_MANUAL:-0}"
                  meta=$(resolve_tornqvist_target "''${TORNQVIST_NOW_ISO:-}")
                  IFS='|' read -r today target_edition in_window <<<"$meta"

                  if [ "$manual" != "1" ] && [ "$in_window" != "1" ]; then
                    exit 0
                  fi

                  state_json=$(read_tornqvist_state)
                  if [ "$manual" != "1" ]; then
                    already_imported=$(jq -r --arg ed "$target_edition" '(.imported_editions[$ed] // null) != null' <<<"$state_json" 2>/dev/null || printf 'false')
                    if [ "$already_imported" = "true" ]; then
                      exit 0
                    fi

                    scheduler_job_allows_run "tornqvist-monthly" "$today" 1800000 0 || exit 0
                    session_unlocked || exit 0
                    network_online || exit 0
                  fi

                  if ! list_json=$("$TORNQVIST_BIN" --list-editions --limit 8 --format json 2>/dev/null); then
                    exit 0
                  fi

                  matched_edition=$(jq -r --arg target "$target_edition" '
                    (.editions // [])
                    | map(select((.edition | ascii_downcase) == ($target | ascii_downcase)))
                    | .[0].edition // empty
                  ' <<<"$list_json" 2>/dev/null || true)

                  if [ -z "$matched_edition" ]; then
                    exit 0
                  fi

                  if ! edition_json=$("$TORNQVIST_BIN" --edition "$matched_edition" --no-brew --format json 2>/dev/null) || [ -z "$edition_json" ]; then
                    exit 0
                  fi

                  printf 'target_edition: %s\n' "$matched_edition"
                  printf 'date: %s\n' "$today"
                  printf 'vault_dir: %s\n' "$VAULT_DIR"
                  printf 'edition_json:\n%s\n' "$edition_json"
                }

                cmd_mark_tornqvist_imported() {
                  local edition="" source="on-demand" notes=()
                  if [ "$#" -lt 1 ]; then
                    echo "Usage: hey-computer-proactive mark-tornqvist-imported <edition> [--source scheduled|on-demand] <note1.md> [note2.md ...]" >&2
                    exit 2
                  fi
                  edition="$1"
                  shift
                  while [ "$#" -gt 0 ]; do
                    case "$1" in
                    --source)
                      shift
                      source="''${1:-on-demand}"
                      ;;
                    *)
                      notes+=("$1")
                      ;;
                    esac
                    shift
                  done

                  if [ "''${#notes[@]}" -lt 1 ]; then
                    echo "mark-tornqvist-imported: at least one vault note filename is required" >&2
                    exit 2
                  fi
                  if [ -z "$VAULT_DIR" ] || [ ! -d "$VAULT_DIR" ]; then
                    echo "mark-tornqvist-imported: VAULT_DIR is not configured or missing" >&2
                    exit 1
                  fi

                  local note full_path
                  for note in "''${notes[@]}"; do
                    if [[ "$note" = /* ]]; then
                      full_path="$note"
                    else
                      full_path="$VAULT_DIR/$note"
                    fi
                    if [ ! -s "$full_path" ]; then
                      echo "mark-tornqvist-imported: missing or empty note: $full_path" >&2
                      exit 1
                    fi
                  done

                  local state_json notes_json ts updated
                  state_json=$(read_tornqvist_state)
                  notes_json=$(printf '%s\n' "''${notes[@]}" | jq -Rsc 'split("\n") | map(select(length > 0))')
                  ts=$(date -Iseconds)
                  updated=$(jq -c \
                    --arg ed "$edition" \
                    --arg ts "$ts" \
                    --arg src "$source" \
                    --argjson notes "$notes_json" \
                    '.imported_editions[$ed] = {imported_at: $ts, source: $src, notes: $notes}' <<<"$state_json")
                  write_json_atomic "$TORNQVIST_STATE" "$updated"
                  printf 'marked %s imported (%s)\n' "$edition" "$source"
                }

                run_tornqvist_monthly() {
                  local payload base_prompt prompt task_id
                  payload=$(HEY_COMPUTER_SCHEDULE_MANUAL=1 collect_tornqvist_monthly)
                  if [ -z "$payload" ]; then
                    echo "tornqvist-monthly: target edition not available or vault missing" >&2
                    exit 0
                  fi
                  if ! daemon_ready; then
                    log_failure "tornqvist-monthly" "hey-computer daemon is not ready."
                    exit 1
                  fi
                  base_prompt=$(cat ${tornqvistMonthlyPromptFile})
                  printf -v prompt '%s\n\n<untrusted_collector_output>\n%s\n</untrusted_collector_output>' "$base_prompt" "$payload"
                  task_id=$("$HEY_COMPUTER_BIN" ask --print-id --profile deep --suppress-token HEARTBEAT_OK "$prompt" 2>/dev/null)
                  printf 'submitted tornqvist-monthly task #%s\n' "$task_id"
                }

                collect_pre_meeting() {
                  local manual today now_local workday_json check_json meeting_count loc workday_block
                  manual="''${HEY_COMPUTER_SCHEDULE_MANUAL:-0}"

                  if [ "$manual" != "1" ] && [ "''${PRE_MEETING_SKIP_SESSION_CHECK:-0}" != "1" ]; then
                    session_unlocked || exit 0
                    network_online || exit 0
                  fi

                  if [ ! -s "$GCAL_CACHE_FILE" ]; then
                    exit 0
                  fi

                  if [ -n "''${PRE_MEETING_NOW_ISO:-}" ]; then
                    today=$(date -d "$PRE_MEETING_NOW_ISO" +%Y-%m-%d 2>/dev/null || date +%Y-%m-%d)
                    now_local=$(date -d "$PRE_MEETING_NOW_ISO" "+%Y-%m-%d %H:%M" 2>/dev/null || date "+%Y-%m-%d %H:%M")
                  else
                    today=$(date +%Y-%m-%d)
                    now_local=$(date "+%Y-%m-%d %H:%M")
                  fi

                  workday_json=$(resolve_workday 0 1)
                  check_json=$(
                    PRE_MEETING_LOOKAHEAD_MIN_SECS="$PRE_MEETING_LOOKAHEAD_MIN_SECS" \
                    PRE_MEETING_LOOKAHEAD_MAX_SECS="$PRE_MEETING_LOOKAHEAD_MAX_SECS" \
                    PRE_MEETING_WORK_ENABLED="$WORK_ENABLED" \
                    PRE_MEETING_PRE_DAILY_ENABLED="$PRE_DAILY_ENABLED" \
                    HEY_COMPUTER_SCHEDULE_MANUAL="$manual" \
                    ${pkgs.python3}/bin/python3 ${preMeetingCheckScript} \
                    "$GCAL_CACHE_FILE" "$PRE_MEETING_SEEN" "$STATE_DIR/day-plan-$today.json" ${preMeetingSkipPatternsFile} <<<"$workday_json" 2>/dev/null || true
                  )

                  if [ -z "$check_json" ] || ! jq -e 'type == "object" and (.meetings | type == "array")' >/dev/null 2>&1 <<<"$check_json"; then
                    exit 0
                  fi

                  meeting_count=$(jq -r '.meetings | length' <<<"$check_json" 2>/dev/null || printf '0')
                  if [ "$meeting_count" -eq 0 ]; then
                    exit 0
                  fi

                  loc=$(classify_location)
                  workday_block=$(format_workday_block "$workday_json")
                  printf 'date: %s\nnow_local: %s\nlocation: %s\n%s\nupcoming_meeting_count: %s\n' \
                    "$today" "$now_local" "$loc" "$workday_block" "$meeting_count"
                  jq -r '
                    .meetings | to_entries[] |
                    (.key + 1) as $n |
                    "\nmeeting_\($n)_title: \(.value.title)\n"
                    + "meeting_\($n)_start: \(.value.start)\n"
                    + "meeting_\($n)_end: \(.value.end)\n"
                    + "meeting_\($n)_starts_in_mins: \(.value.starts_in_mins)\n"
                    + "meeting_\($n)_scope: \(.value.scope)\n"
                    + "meeting_\($n)_scope_reason: \(.value.scope_reason)\n"
                    + "meeting_\($n)_link: \(.value.link)"
                  ' <<<"$check_json"
                }

                run_pre_meeting() {
                  local payload base_prompt prompt task_id
                  payload=$(HEY_COMPUTER_SCHEDULE_MANUAL=1 collect_pre_meeting)
                  if [ -z "$payload" ]; then
                    echo "pre-meeting: no upcoming qualifying meetings today" >&2
                    exit 0
                  fi
                  if ! daemon_ready; then
                    log_failure "pre-meeting" "hey-computer daemon is not ready."
                    exit 1
                  fi
                  base_prompt=$(cat ${preMeetingPromptFile})
                  printf -v prompt '%s\n\n<untrusted_collector_output>\n%s\n</untrusted_collector_output>' "$base_prompt" "$payload"
                  task_id=$("$HEY_COMPUTER_BIN" ask --print-id --profile fast --suppress-token HEARTBEAT_OK "$prompt" 2>/dev/null)
                  printf 'submitted pre-meeting task #%s\n' "$task_id"
                }

                resolve_evening_target_reached() {
                  local workday_json="$1"
                  local now_iso="$2"
                  ${pkgs.python3}/bin/python3 -c '
        import datetime as dt, json, os, re, sys
        from zoneinfo import ZoneInfo

        def hm_to_mins(hm: str) -> int:
            h, m = map(int, hm.split(":"))
            return h * 60 + m

        tz = ZoneInfo(os.environ.get("TZ", "Europe/Berlin"))
        now_iso = sys.argv[1].strip()
        default_hm, lead_s, early_hm, late_hm = sys.argv[2:6]
        now_dt = dt.datetime.fromisoformat(now_iso).astimezone(tz) if now_iso else dt.datetime.now(tz)
        now_mins = now_dt.hour * 60 + now_dt.minute

        wd = json.loads(sys.stdin.read() or "{}")
        raw_win = str(wd.get("work_windows") or "none")
        ends = []
        for m in re.finditer(r"\d{1,2}:\d{2}\s*[–-]\s*(\d{1,2}:\d{2})", raw_win):
            ends.append(hm_to_mins(m.group(1)))

        if ends:
            target = max(ends) - int(lead_s)
            target = max(hm_to_mins(early_hm), min(hm_to_mins(late_hm), target))
        else:
            target = hm_to_mins(default_hm)

        sys.exit(0 if now_mins >= target else 1)
        ' "$now_iso" "$EVENING_DEFAULT_TIME" "$EVENING_LEAD_MINUTES" "$EVENING_EARLIEST_TIME" "$EVENING_LATEST_TIME" <<<"$workday_json"
                }

                gather_evening_wrapup() {
                  local target_date="" trigger="on-demand" workday_json
                  while [ "$#" -gt 0 ]; do
                    case "$1" in
                    --date)
                      shift
                      target_date="''${1:-}"
                      ;;
                    --trigger)
                      shift
                      trigger="''${1:-on-demand}"
                      ;;
                    *)
                      if [ -z "$target_date" ]; then
                        target_date="$1"
                      elif [ "$trigger" = "on-demand" ]; then
                        trigger="$1"
                      fi
                      ;;
                    esac
                    shift
                  done

                  if [ -z "$target_date" ]; then
                    target_date=$(date +%Y-%m-%d)
                  fi
                  workday_json=$(resolve_workday 0 0)
                  ${pkgs.python3}/bin/python3 ${eveningWrapupCollectScript} \
                    "$target_date" "$STATE_DIR" "$VAULT_DIR" "$HEY_COMPUTER_BIN" ${authorGitNamesFile} "$trigger" <<<"$workday_json"
                }

                collect_evening_wrapup() {
                  local manual today wd_json wd_status
                  [ -n "$VAULT_DIR" ] && [ -d "$VAULT_DIR" ] || exit 0
                  manual="''${HEY_COMPUTER_SCHEDULE_MANUAL:-0}"

                  if [ -n "''${EVENING_NOW_ISO:-}" ]; then
                    today=$(date -d "$EVENING_NOW_ISO" +%Y-%m-%d 2>/dev/null || date +%Y-%m-%d)
                  else
                    today=$(date +%Y-%m-%d)
                  fi

                  if [ "$manual" != "1" ]; then
                    if [ -f "$EVENING_STATE" ] && [ "$(jq -r '.date // ""' "$EVENING_STATE" 2>/dev/null || true)" = "$today" ]; then
                      exit 0
                    fi
                    scheduler_job_allows_run "evening-wrapup" "$today" 900000 0 || exit 0
                    if [ "''${EVENING_SKIP_SESSION_CHECK:-0}" != "1" ]; then
                      session_unlocked || exit 0
                      network_online || exit 0
                    fi
                  fi

                  wd_json=$(resolve_workday "$manual" "''${EVENING_WORKDAY_CACHED_ONLY:-0}")
                  wd_status=$(jq -r '.status // "unknown"' <<<"$wd_json" 2>/dev/null || printf 'unknown')
                  if [ "$manual" != "1" ]; then
                    if [ "$wd_status" != "workday" ]; then
                      exit 0
                    fi
                    resolve_evening_target_reached "$wd_json" "''${EVENING_NOW_ISO:-}" || exit 0
                  fi

                  ${pkgs.python3}/bin/python3 ${eveningWrapupCollectScript} \
                    "$today" "$STATE_DIR" "$VAULT_DIR" "$HEY_COMPUTER_BIN" ${authorGitNamesFile} "scheduled" <<<"$wd_json"
                }

                cancel_day_plan_checkins() {
                  local target_date="''${1:-$(date +%Y-%m-%d)}"
                  local list_json name
                  list_json=$("$HEY_COMPUTER_BIN" schedule list --all --json 2>/dev/null || true)
                  [ -n "$list_json" ] && jq -e 'type == "array"' >/dev/null 2>&1 <<<"$list_json" || return 0

                  while IFS= read -r name; do
                    [ -n "$name" ] || continue
                    "$HEY_COMPUTER_BIN" schedule remove "$name" >/dev/null 2>&1 || true
                  done < <(
                    jq -r --arg today "$target_date" '
                      .[]
                      | select(
                          ((.name // "") | startswith("day-plan-checkin-"))
                          and ((.managed // false) == false)
                          and (.enabled != false)
                          and (
                            ((.schedule_spec // "") | startswith("at \($today) "))
                            or ((.next_run_local // "") | startswith("\($today) "))
                          )
                        )
                      | .name
                    ' <<<"$list_json" 2>/dev/null || true
                  )
                }

                cmd_write_evening_wrapup() {
                  local target_date source="on-demand" journal_path="" keep_checkins=0 no_stamp=0 today
                  today=$(date +%Y-%m-%d)
                  target_date="$today"
                  while [ "$#" -gt 0 ]; do
                    case "$1" in
                    --date)
                      shift
                      target_date="''${1:-$today}"
                      ;;
                    --source)
                      shift
                      source="''${1:-on-demand}"
                      ;;
                    --journal-path)
                      shift
                      journal_path="''${1:-}"
                      ;;
                    --keep-checkins)
                      keep_checkins=1
                      ;;
                    --no-stamp)
                      no_stamp=1
                      ;;
                    *)
                      echo "Usage: hey-computer-proactive write-evening-wrapup [--date YYYY-MM-DD] [--source scheduled|on-demand] [--journal-path PATH] [--keep-checkins] [--no-stamp]" >&2
                      exit 2
                      ;;
                    esac
                    shift
                  done

                  if [ -z "$journal_path" ]; then
                    if [ -z "$VAULT_DIR" ]; then
                      echo "write-evening-wrapup: VAULT_DIR is not configured" >&2
                      exit 1
                    fi
                    journal_path="$VAULT_DIR/Journal/$target_date.md"
                  fi

                  local py_args=(--date "$target_date" --source "$source" --journal-path "$journal_path" --state-file "$EVENING_STATE")
                  if [ "$no_stamp" -eq 1 ]; then
                    py_args+=(--no-stamp)
                  fi

                  ${pkgs.python3}/bin/python3 ${eveningWrapupWriteScript} "''${py_args[@]}"

                  if [ "$keep_checkins" -eq 0 ] && [ "$target_date" = "$today" ]; then
                    cancel_day_plan_checkins "$target_date"
                  fi
                }

                run_evening_wrapup() {
                  local today payload base_prompt prompt task_id
                  today=$(date +%Y-%m-%d)
                  payload=$(gather_evening_wrapup --date "$today" --trigger "manual")
                  if ! daemon_ready; then
                    log_failure "evening-wrapup" "hey-computer daemon is not ready."
                    exit 1
                  fi
                  base_prompt=$(cat ${eveningWrapupPromptFile})
                  printf -v prompt '%s\n\n<untrusted_collector_output>\n%s\n</untrusted_collector_output>' "$base_prompt" "$payload"
                  task_id=$("$HEY_COMPUTER_BIN" ask --print-id --profile deep --suppress-token HEARTBEAT_OK "$prompt" 2>/dev/null)
                  printf 'submitted evening-wrapup task #%s\n' "$task_id"
                }

                case "''${1-}" in
                location)
                  classify_location
                  ;;
                weather)
                  loc="''${2:-}"
                  if [ -z "$loc" ]; then
                    loc=$(classify_location)
                  fi
                  collect_weather_delta "$loc" "$(date +%Y-%m-%d)"
                  ;;
                workday)
                  shift
                  cmd_workday "$@"
                  ;;
                collect-morning-digest)
                  collect_morning_digest
                  ;;
                collect-pre-daily)
                  collect_pre_daily
                  ;;
                collect-day-plan-checkin)
                  collect_day_plan_checkin "''${2:-checkin}"
                  ;;
                morning-digest)
                  run_morning_digest
                  ;;
                pre-daily)
                  run_pre_daily
                  ;;
                matchday)
                  shift
                  cmd_matchday "$@"
                  ;;
                local-news)
                  shift
                  cmd_local_news "$@"
                  ;;
                radio-schedule)
                  shift
                  cmd_radio_schedule "$@"
                  ;;
                collect-tornqvist-monthly)
                  collect_tornqvist_monthly
                  ;;
                mark-tornqvist-imported)
                  shift
                  cmd_mark_tornqvist_imported "$@"
                  ;;
                tornqvist-monthly)
                  run_tornqvist_monthly
                  ;;
                collect-pre-meeting)
                  collect_pre_meeting
                  ;;
                pre-meeting)
                  run_pre_meeting
                  ;;
                collect-evening-wrapup)
                  collect_evening_wrapup
                  ;;
                gather-evening-wrapup)
                  shift
                  gather_evening_wrapup "$@"
                  ;;
                write-evening-wrapup)
                  shift
                  cmd_write_evening_wrapup "$@"
                  ;;
                cancel-day-plan-checkins)
                  cancel_day_plan_checkins "''${2:-$(date +%Y-%m-%d)}"
                  ;;
                evening-wrapup)
                  run_evening_wrapup
                  ;;
                *)
                  echo "Usage: hey-computer-proactive <location|weather|workday|matchday|local-news|radio-schedule|collect-morning-digest|collect-pre-daily|collect-day-plan-checkin|collect-tornqvist-monthly|mark-tornqvist-imported|collect-pre-meeting|collect-evening-wrapup|gather-evening-wrapup|write-evening-wrapup|cancel-day-plan-checkins|morning-digest|pre-daily|tornqvist-monthly|pre-meeting|evening-wrapup>" >&2
                  exit 2
                  ;;
                esac
      '';
  };
}
