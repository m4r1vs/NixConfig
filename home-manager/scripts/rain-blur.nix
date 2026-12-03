{
  pkgs,
  lib,
  config,
  systemArgs,
  helpers,
  host,
  ...
}: let
  hmCfg = config.home-manager.users.${systemArgs.username} or {};
  rainCfg = hmCfg.services.configured.rain-blur or {};
  darkmanCfg = hmCfg.services.configured.darkman or {};
  lat = toString (rainCfg.latitude or darkmanCfg.latitude or 53.54);
  lon = toString (rainCfg.longitude or darkmanCfg.longitude or 9.98);
in {
  rain-blur = helpers.mkScript {
    name = "rain-blur";
    runtimeInputs =
      [
        pkgs.coreutils
        pkgs.curl
        pkgs.jq
      ]
      ++ lib.optionals host.hasPowerProfiles [pkgs.power-profiles-daemon]
      ++ lib.optionals (host.windowManager == "hyprland") [pkgs.hyprland];
    text =
      # bash
      ''
        STATE_FILE="''${XDG_RUNTIME_DIR:-/tmp}/rain-blur-state"
        POWERMODE_VERY_LIGHT="''${XDG_RUNTIME_DIR:-/tmp}/powermode-very-light"
        GAME_MODE_ACTIVE="''${XDG_RUNTIME_DIR:-/tmp}/hypr-game-mode/active"
        LAT="${lat}"
        LON="${lon}"
        # Cache stays valid for 90 min on mode switches; refresh if >= 60 min old;
        # fall back to kawase if offline for > 2 hours.
        FRESH_TTL=5400
        STALE_REFRESH_TTL=3600
        OFFLINE_FALLBACK_TTL=7200

        ensure_hypr_env() {
          ${lib.optionalString (host.windowManager == "hyprland") ''
          if [ -z "''${HYPRLAND_INSTANCE_SIGNATURE:-}" ]; then
            local sig
            sig=$(hyprctl instances -j 2>/dev/null | jq -r '.[0].instance // empty' || true)
            if [ -n "$sig" ]; then
              export HYPRLAND_INSTANCE_SIGNATURE="$sig"
            fi
          fi
        ''}
          :
        }

        current_powermode() {
          ${
          if host.hasPowerProfiles
          then ''
            local ppd
            ppd=$(powerprofilesctl get 2>/dev/null || printf 'balanced')
            if [ "$ppd" = "power-saver" ] && [ -e "$POWERMODE_VERY_LIGHT" ]; then
              printf 'very-light\n'
            else
              case "$ppd" in
                performance) printf 'performance\n' ;;
                balanced) printf 'auto\n' ;;
                power-saver) printf 'light\n' ;;
                *) printf 'auto\n' ;;
              esac
            fi
          ''
          else ''
            # Desktops without power-profiles-daemon are always on AC.
            printf 'performance\n'
          ''
        }
        }

        mode_allows_drops() {
          case "$1" in
            performance | auto) return 0 ;;
            *) return 1 ;;
          esac
        }

        cache_age() {
          if [ ! -r "$STATE_FILE" ]; then
            printf '%s\n' 999999
            return 0
          fi
          local checked now
          checked=$(jq -r '.checked_at // 0' "$STATE_FILE" 2>/dev/null || printf '0')
          now=$(date +%s)
          if ! [[ "$checked" =~ ^[0-9]+$ ]] || [ "$checked" -le 0 ] || [ "$checked" -gt "$now" ]; then
            printf '%s\n' 999999
            return 0
          fi
          printf '%s\n' $((now - checked))
        }

        cached_intensity() {
          local max_age="''${1:-$FRESH_TTL}"
          if [ ! -r "$STATE_FILE" ]; then
            printf 'dry\n'
            return 0
          fi
          local age
          age=$(cache_age)
          if [ "$age" -gt "$max_age" ]; then
            printf 'dry\n'
            return 0
          fi
          local intensity
          intensity=$(jq -r '.intensity // "dry"' "$STATE_FILE" 2>/dev/null || printf 'dry')
          case "$intensity" in
            dry | drizzle | rain | storm) printf '%s\n' "$intensity" ;;
            *) printf 'dry\n' ;;
          esac
        }

        lua_fields_for_intensity() {
          case "$1" in
            drizzle)
              printf ', variant = 3, drops = { speed = 3.0 }, glass = { size = 40, refraction = 9, roughness = 0.45 }\n'
              ;;
            rain)
              printf ', variant = 3, drops = { speed = 3.0 }, glass = { size = 40, refraction = 20, roughness = 1.0 }\n'
              ;;
            storm)
              printf ', variant = 3, drops = { speed = 6.5 }, glass = { size = 40, refraction = 20, roughness = 1.0 }\n'
              ;;
            *)
              printf ', variant = 0\n'
              ;;
          esac
        }

        apply_intensity() {
          ${lib.optionalString (host.windowManager == "hyprland") ''
          local intensity="$1"
          ensure_hypr_env
          if [ -z "''${HYPRLAND_INSTANCE_SIGNATURE:-}" ]; then
            return 0
          fi

          local lua=""
          case "$intensity" in
            drizzle)
              lua='if hl.get_config("decoration.blur.variant") ~= 3 or math.abs((hl.get_config("decoration.blur.drops.speed") or 0) - 3.0) > 0.01 or math.abs((hl.get_config("decoration.blur.glass.size") or 0) - 40) > 0.01 or math.abs((hl.get_config("decoration.blur.glass.refraction") or 0) - 9) > 0.01 or math.abs((hl.get_config("decoration.blur.glass.roughness") or 0) - 0.45) > 0.01 then hl.config({ decoration = { blur = { variant = 3, drops = { speed = 3.0 }, glass = { size = 40, refraction = 9, roughness = 0.45 } } } }) end'
              ;;
            rain)
              lua='if hl.get_config("decoration.blur.variant") ~= 3 or math.abs((hl.get_config("decoration.blur.drops.speed") or 0) - 3.0) > 0.01 or math.abs((hl.get_config("decoration.blur.glass.size") or 0) - 40) > 0.01 or math.abs((hl.get_config("decoration.blur.glass.refraction") or 0) - 20) > 0.01 or math.abs((hl.get_config("decoration.blur.glass.roughness") or 0) - 1.0) > 0.01 then hl.config({ decoration = { blur = { variant = 3, drops = { speed = 3.0 }, glass = { size = 40, refraction = 20, roughness = 1.0 } } } }) end'
              ;;
            storm)
              lua='if hl.get_config("decoration.blur.variant") ~= 3 or math.abs((hl.get_config("decoration.blur.drops.speed") or 0) - 6.5) > 0.01 or math.abs((hl.get_config("decoration.blur.glass.size") or 0) - 40) > 0.01 or math.abs((hl.get_config("decoration.blur.glass.refraction") or 0) - 20) > 0.01 or math.abs((hl.get_config("decoration.blur.glass.roughness") or 0) - 1.0) > 0.01 then hl.config({ decoration = { blur = { variant = 3, drops = { speed = 6.5 }, glass = { size = 40, refraction = 20, roughness = 1.0 } } } }) end'
              ;;
            *)
              lua='if hl.get_config("decoration.blur.variant") ~= 0 then hl.config({ decoration = { blur = { variant = 0 } } }) end'
              ;;
          esac

          hyprctl eval "$lua" >/dev/null 2>&1 || true
        ''}
          : "$1"
        }

        write_state() {
          local intensity="$1"
          local weather_code="$2"
          local rain_mm="$3"
          local source="$4"
          local now tmp
          now=$(date +%s)
          tmp=$(mktemp "''${STATE_FILE}.XXXXXX")
          jq -n -c \
            --arg intensity "$intensity" \
            --argjson weather_code "$weather_code" \
            --argjson rain_mm "$rain_mm" \
            --arg source "$source" \
            --argjson checked_at "$now" \
            '{intensity: $intensity, weather_code: $weather_code, rain_mm: $rain_mm, source: $source, checked_at: $checked_at}' \
            > "$tmp"
          mv -f "$tmp" "$STATE_FILE"
        }

        cmd_sync() {
          local if_stale=0
          if [ "''${1-}" = "--if-stale" ]; then
            if_stale=1
          fi

          if [ -f "$GAME_MODE_ACTIVE" ]; then
            return 0
          fi

          local mode
          mode=$(current_powermode)
          if ! mode_allows_drops "$mode"; then
            # Gated on auto/performance: skip network check and ensure drops is off.
            apply_intensity dry
            return 0
          fi

          if [ "$if_stale" -eq 1 ]; then
            local age
            age=$(cache_age)
            if [ "$age" -lt "$STALE_REFRESH_TTL" ]; then
              return 0
            fi
          fi

          local api_json
          if ! api_json=$(curl -fsSL --connect-timeout 3 --max-time 6 --get \
            --data-urlencode "latitude=$LAT" \
            --data-urlencode "longitude=$LON" \
            --data-urlencode "current=rain,showers,weather_code" \
            "https://api.open-meteo.com/v1/forecast" 2>/dev/null); then
            echo "rain-blur: failed to fetch Open-Meteo weather (offline or timeout)" >&2
            if [ "$(cache_age)" -gt "$OFFLINE_FALLBACK_TTL" ]; then
              apply_intensity dry
            fi
            return 0
          fi

          local parsed intensity weather_code rain_mm
          if ! parsed=$(jq -r '
            (.current.weather_code // -1) as $c |
            ((.current.rain // 0) + (.current.showers // 0)) as $mm |
            (
              if ($c == 65 or $c == 67 or $c == 82 or $c == 95 or $c == 96 or $c == 99 or $mm >= 1.5) then "storm"
              elif ($c == 61 or $c == 63 or $c == 66 or $c == 80 or $c == 81 or $mm >= 0.2) then "rain"
              elif ($c == 51 or $c == 53 or $c == 55 or $c == 56 or $c == 57 or $mm > 0) then "drizzle"
              else "dry"
              end
            ) as $intensity |
            "\($intensity)\t\($c)\t\($mm)"
          ' <<<"$api_json" 2>/dev/null) || [ -z "$parsed" ]; then
            echo "rain-blur: invalid Open-Meteo response" >&2
            return 0
          fi

          IFS=$'\t' read -r intensity weather_code rain_mm <<<"$parsed"
          write_state "$intensity" "$weather_code" "$rain_mm" "open-meteo"

          # Re-check power mode in case it changed during the network request.
          mode=$(current_powermode)
          if [ -f "$GAME_MODE_ACTIVE" ] || ! mode_allows_drops "$mode"; then
            apply_intensity dry
            return 0
          fi

          apply_intensity "$intensity"
        }

        cmd_blur_lua() {
          local mode="''${1:-$(current_powermode)}"
          if ! mode_allows_drops "$mode"; then
            lua_fields_for_intensity dry
            return 0
          fi
          local intensity
          intensity=$(cached_intensity "$FRESH_TTL")
          lua_fields_for_intensity "$intensity"
        }

        cmd_simulate() {
          local level="''${1-}"
          case "$level" in
            dry | drizzle | rain | storm) ;;
            *)
              echo "Usage: rain-blur simulate {dry|drizzle|rain|storm}" >&2
              exit 1
              ;;
          esac
          write_state "$level" -1 0 "simulated"
          local mode
          mode=$(current_powermode)
          if [ -f "$GAME_MODE_ACTIVE" ] || ! mode_allows_drops "$mode"; then
            apply_intensity dry
          else
            apply_intensity "$level"
          fi
        }

        cmd_status() {
          local mode age
          mode=$(current_powermode)
          age=$(cache_age)
          printf 'Power mode: %s (drops allowed: %s)\n' "$mode" "$(mode_allows_drops "$mode" && printf yes || printf no)"
          if [ -r "$STATE_FILE" ]; then
            printf 'Cached state (%ss old): %s\n' "$age" "$(cat "$STATE_FILE")"
          else
            printf 'Cached state: none\n'
          fi
          ${lib.optionalString (host.windowManager == "hyprland") ''
          ensure_hypr_env
          if [ -n "''${HYPRLAND_INSTANCE_SIGNATURE:-}" ]; then
            local variant speed size refraction roughness
            variant=$(hyprctl getoption decoration:blur:variant -j 2>/dev/null | jq -r '.int // "?"' || printf '?')
            speed=$(hyprctl getoption decoration:blur:drops:speed -j 2>/dev/null | jq -r '.float // "?"' || printf '?')
            size=$(hyprctl getoption decoration:blur:glass:size -j 2>/dev/null | jq -r '.float // "?"' || printf '?')
            refraction=$(hyprctl getoption decoration:blur:glass:refraction -j 2>/dev/null | jq -r '.float // "?"' || printf '?')
            roughness=$(hyprctl getoption decoration:blur:glass:roughness -j 2>/dev/null | jq -r '.float // "?"' || printf '?')
            printf 'Hyprland blur: variant=%s drops.speed=%s glass.size=%s glass.refraction=%s glass.roughness=%s\n' \
              "$variant" "$speed" "$size" "$refraction" "$roughness"
          fi
        ''}
        }

        case "''${1-}" in
          sync)
            shift
            cmd_sync "''$@"
            ;;
          blur-lua)
            shift
            cmd_blur_lua "''${1-}"
            ;;
          simulate)
            shift
            cmd_simulate "''${1-}"
            ;;
          status)
            cmd_status
            ;;
          *)
            echo "Usage: rain-blur {sync [--if-stale]|blur-lua [mode]|simulate {dry|drizzle|rain|storm}|status}" >&2
            exit 1
            ;;
        esac
      '';
  };
}
