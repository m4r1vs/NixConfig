{
  host,
  lib,
  config,
  osConfig,
  inputs,
  pkgs,
  scripts,
  systemArgs,
  ...
}:
with lib; let
  cfg = config.programs.configured.hey-computer;
  inherit (host) isDarwin;
  helpers = import ../scriptLib.nix {
    inherit pkgs;
    config = osConfig;
  };
  browserCfg = config.programs.configured.browser;
  browser = browserCfg.resolved.default;
  inherit (config.programs.configured.waybar) weatherLocation;
  voiceCmd = config.programs.configured.npu-dictate.voiceCommand;
  appNames = sort lessThan (attrNames voiceCmd.apps);
  hasNetbird = osConfig.services.netbird.enable or false;
  hasSwaync = config.services.configured.swaync.enable;
  ageSecrets = osConfig.age.secrets or {};
  hasNightlight = config.services.configured.hyprsunset.enable;
  hasDarkman = config.services.configured.darkman.enable;
  hasOpenhue = config.programs.configured.openhue.enable;
  hasGalaxyBuds = config.programs.configured.galaxy-buds.enable;
  hasKdeConnect = config.services.configured.kdeconnect.enable;
  inherit (cfg) googleWorkspace;
  personalGoogleEmail = cfg.personalEmail;
  workEnabled = cfg.work.enable;
  workGoogleEmail = cfg.work.email;
  workSlackEmailDmChannel = cfg.work.slackEmailDmChannel;
  mcpServers = optionalAttrs config.programs.configured.mcp.enable config.programs.mcp.servers;
  enabledMcpNames = unique (
    (attrNames (
      filterAttrs (_: s: (s.enabled or true) != false && (s.disabled or false) != true) mcpServers
    ))
    ++ optional googleWorkspace.enable "google-workspace"
  );
  # Keep heavy dev-doc MCPs (context7, nixos) off the default `fast` voice profile;
  # `deep` inherits all enabled MCP servers.
  fastMcpServers = filter (name: !(elem name ["context7" "nixos"])) enabledMcpNames;

  # Launches the default browser with the work or personal profile in its own
  # systemd scope so windows outlive hey-computer daemon restarts.
  openBrowser = pkgs.writeShellScript "open-browser" ''
    set -euo pipefail
    role="''${1:-work}"
    shift || true
    case "$role" in
      work) profile=${escapeShellArg browserCfg.resolved.workProfile} ;;
      personal) profile=${escapeShellArg browserCfg.resolved.personalProfile} ;;
      Default|Secondary) profile="$role" ;;
      *)
        echo "Usage: open-browser [work|personal|Default|Secondary] [url...]" >&2
        exit 2
        ;;
    esac
    exec ${pkgs.systemd}/bin/systemd-run --user --scope --quiet --collect -- \
      ${scripts.launch-browser-profile} "$profile" "$@"
  '';

  openYazi = pkgs.writeShellScript "open-yazi" ''
    set -euo pipefail
    target="''${1:-$HOME/Downloads}"
    if [[ "$target" == "~/"* ]]; then
      target="$HOME/''${target#"~/"}"
    elif [ "$target" = "~" ]; then
      target="$HOME"
    fi
    if [ ! -e "$target" ]; then
      echo "open-yazi: path does not exist: $target" >&2
      exit 1
    fi
    target=$(${pkgs.coreutils}/bin/realpath -s -- "$target")
    if instances=$(${pkgs.hyprland}/bin/hyprctl instances -j 2>/dev/null); then
      IFS='|' read -r sig wl < <(${pkgs.jq}/bin/jq -r \
        --arg sig "''${HYPRLAND_INSTANCE_SIGNATURE:-}" \
        --arg wl "''${WAYLAND_DISPLAY:-}" \
        '((map(select(.instance == $sig)) + map(select(.wl_socket == $wl)) + .)[0] // {}) | "\(.instance // "")|\(.wl_socket // "")"' \
        <<<"$instances") || true
      [ -z "''${sig:-}" ] || export HYPRLAND_INSTANCE_SIGNATURE="$sig"
      [ -z "''${wl:-}" ] || export WAYLAND_DISPLAY="$wl"
    fi
    nohup ${pkgs.systemd}/bin/systemd-run --user --scope --quiet --collect \
      --setenv=WAYLAND_DISPLAY="''${WAYLAND_DISPLAY:-wayland-1}" \
      --setenv=HYPRLAND_INSTANCE_SIGNATURE="''${HYPRLAND_INSTANCE_SIGNATURE:-}" \
      -- ${getExe pkgs.ghostty} --class=ghostty.yazi -e ${pkgs.yazi}/bin/yazi -- "$target" </dev/null >/dev/null 2>&1 &
    printf 'Opened Yazi at %s\n' "$target"
  '';

  phoneScript = pkgs.writeShellScript "phone" ''
    set -euo pipefail
    cli="${config.services.kdeconnect.package}/bin/kdeconnect-cli"
    busctl="${pkgs.systemd}/bin/busctl"

    usage() {
      cat <<'EOF'
    Usage: phone [-d <id|name>] <command> [args...]
      status | battery       Show phone name, battery %, charging state, and network
      ring                   Ring phone at max volume to help find it
      ping [message]         Send a ping notification to the phone
      share <path-or-url>    Send a file or URL to the phone
      text <message>         Share text to the phone (or read from stdin)
      clipboard              Send PC clipboard contents to the phone
      notifications          List active notifications on the phone
      list                   List reachable paired KDE Connect devices
    EOF
    }

    unquote_busctl_str() {
      local v="$1"
      v="''${v#s \"}"
      v="''${v%\"}"
      printf '%s' "$v"
    }

    resolve_device() {
      local requested="$1"
      local line dev_id dev_name
      if [ -n "$requested" ]; then
        while IFS= read -r line; do
          [ -n "$line" ] || continue
          dev_id="''${line%% *}"
          dev_name="''${line#* }"
          if [ "$dev_id" = "$requested" ] || [ "$dev_name" = "$requested" ]; then
            printf '%s\n' "$dev_id"
            return 0
          fi
        done < <("$cli" -a --id-name-only 2>/dev/null || true)
        echo "phone: device '$requested' is not reachable or not paired" >&2
        "$cli" -a --id-name-only >&2 || true
        return 1
      fi

      local ids=()
      local raw_id
      while IFS= read -r raw_id; do
        [ -n "$raw_id" ] || continue
        ids+=("$raw_id")
      done < <("$cli" -a --id-only 2>/dev/null || true)

      if [ "''${#ids[@]}" -eq 0 ]; then
        echo "phone: no reachable paired KDE Connect device found" >&2
        return 1
      elif [ "''${#ids[@]}" -eq 1 ]; then
        printf '%s\n' "''${ids[0]}"
        return 0
      fi

      local phone_ids=()
      local id dtype
      for id in "''${ids[@]}"; do
        dtype=$("$busctl" --user get-property org.kde.kdeconnect "/modules/kdeconnect/devices/$id" org.kde.kdeconnect.device type 2>/dev/null || true)
        if [[ "$dtype" == *'"phone"'* ]]; then
          phone_ids+=("$id")
        fi
      done
      if [ "''${#phone_ids[@]}" -eq 1 ]; then
        printf '%s\n' "''${phone_ids[0]}"
        return 0
      fi

      echo "phone: multiple reachable devices found; pass -d <id|name>:" >&2
      "$cli" -a --id-name-only >&2 || true
      return 1
    }

    device_name() {
      local id="$1"
      local raw
      raw=$("$busctl" --user get-property org.kde.kdeconnect "/modules/kdeconnect/devices/$id" org.kde.kdeconnect.device name 2>/dev/null || true)
      if [[ "$raw" == 's "'*'"' ]]; then
        unquote_busctl_str "$raw"
      else
        printf '%s' "$id"
      fi
    }

    device_arg=""
    while [ "$#" -gt 0 ]; do
      case "$1" in
        -d|--device)
          if [ "$#" -lt 2 ]; then
            echo "phone: $1 requires a device ID or name" >&2
            exit 2
          fi
          device_arg="$2"
          shift 2
          ;;
        --device=*)
          device_arg="''${1#--device=}"
          shift
          ;;
        -h|--help|help)
          usage
          exit 0
          ;;
        *)
          break
          ;;
      esac
    done

    cmd="''${1:-}"
    if [ -z "$cmd" ]; then
      usage >&2
      exit 2
    fi
    shift

    if [ "$cmd" = "list" ]; then
      exec "$cli" -a --id-name-only
    fi

    id="$(resolve_device "$device_arg")"
    name="$(device_name "$id")"

    case "$cmd" in
      status|battery)
        charge_raw=$("$busctl" --user get-property org.kde.kdeconnect "/modules/kdeconnect/devices/$id/battery" org.kde.kdeconnect.device.battery charge 2>/dev/null || true)
        charging_raw=$("$busctl" --user get-property org.kde.kdeconnect "/modules/kdeconnect/devices/$id/battery" org.kde.kdeconnect.device.battery isCharging 2>/dev/null || true)
        if [[ "$charge_raw" == i\ * ]]; then
          charge="''${charge_raw#i }%"
        else
          charge="unknown"
        fi
        case "$charging_raw" in
          "b true") charging="charging" ;;
          "b false") charging="discharging" ;;
          *) charging="unknown" ;;
        esac

        net_info=""
        net_type_raw=$("$busctl" --user get-property org.kde.kdeconnect "/modules/kdeconnect/devices/$id/connectivity_report" org.kde.kdeconnect.device.connectivity_report cellularNetworkType 2>/dev/null || true)
        net_strength_raw=$("$busctl" --user get-property org.kde.kdeconnect "/modules/kdeconnect/devices/$id/connectivity_report" org.kde.kdeconnect.device.connectivity_report cellularNetworkStrength 2>/dev/null || true)
        if [[ "$net_type_raw" == 's "'*'"' ]]; then
          net_type="$(unquote_busctl_str "$net_type_raw")"
          if [ -n "$net_type" ]; then
            if [[ "$net_strength_raw" == i\ * ]]; then
              net_info=", network $net_type (''${net_strength_raw#i }/4)"
            else
              net_info=", network $net_type"
            fi
          fi
        fi
        printf '%s (%s): battery %s (%s)%s\n' "$name" "$id" "$charge" "$charging" "$net_info"
        ;;
      ring)
        "$cli" -d "$id" --ring
        printf 'Ringing %s (%s)\n' "$name" "$id"
        ;;
      ping)
        if [ "$#" -gt 0 ]; then
          "$cli" -d "$id" --ping-msg "$*"
        else
          "$cli" -d "$id" --ping
        fi
        ;;
      share)
        if [ "$#" -lt 1 ]; then
          echo "phone: share requires <path-or-url>" >&2
          exit 2
        fi
        for target in "$@"; do
          "$cli" -d "$id" --share "$target"
        done
        ;;
      text|share-text)
        if [ "$#" -gt 0 ]; then
          msg="$*"
        elif [ ! -t 0 ]; then
          msg="$(${pkgs.coreutils}/bin/cat)"
        else
          echo "phone: $cmd requires <message>" >&2
          exit 2
        fi
        if [ -z "$msg" ]; then
          echo "phone: $cmd message is empty" >&2
          exit 2
        fi
        "$cli" -d "$id" --share-text "$msg"
        ;;
      clipboard)
        "$cli" -d "$id" --send-clipboard
        ;;
      notifications)
        "$cli" -d "$id" --list-notifications
        ;;
      *)
        echo "phone: unknown command: $cmd" >&2
        usage >&2
        exit 2
        ;;
    esac
  '';

  # Clean command names on the agent's PATH for the user's own scripts, so
  # SKILL.md stays concise and the agent invokes tested scripts instead of
  # improvising hyprctl / curl pipelines.
  desktopScripts =
    {
      voice-command = voiceCmd.script;
      open-browser = openBrowser;
      inherit
        (scripts)
        caffeinate
        hey-computer-proactive
        toggle-zen
        spotify-like
        random-album-of-the-day
        switch-kb-layout
        transit
        ;
    }
    // optionalAttrs host.hasPowerProfiles {
      inherit (scripts) powermode;
    }
    // optionalAttrs hasNightlight {
      inherit (scripts) nightlight;
    }
    // optionalAttrs hasNetbird {
      inherit (scripts) netbird-vpn;
    }
    // optionalAttrs host.isDev {
      inherit (scripts) open-linear-ticket;
    }
    // optionalAttrs hasDarkman {
      darkman = "${pkgs.darkman}/bin/darkman";
    }
    // optionalAttrs hasOpenhue {
      inherit (scripts) hue-lights;
    }
    // optionalAttrs hasGalaxyBuds {
      inherit (scripts) connect-galaxy-buds;
      GalaxyBudsClient = "${pkgs.galaxy-buds-client}/bin/GalaxyBudsClient";
    }
    // optionalAttrs config.programs.configured.yazi.enable {
      open-yazi = openYazi;
    }
    // optionalAttrs hasKdeConnect {
      phone = phoneScript;
    };

  desktopScriptsPkg = pkgs.runCommand "hey-computer-desktop-scripts" {} ''
    mkdir -p "$out/bin"
    ${concatStringsSep "\n" (mapAttrsToList (name: target: "ln -s ${escapeShellArg (toString target)} \"$out/bin/${name}\"") desktopScripts)}
  '';

  # Directory-of-skills layout ($out/desktop-scripts/SKILL.md) so hey-computer
  # links the skill cleanly as `desktop-scripts` without a Nix store hash prefix.
  desktopScriptsSkill = pkgs.writeTextDir "desktop-scripts/SKILL.md" ''
    ---
    name: desktop-scripts
    description: Runs the user's own tested desktop, launcher, workspace, theme, power, night-light, VPN${optionalString hasKdeConnect ", phone (KDE Connect)"}, and Spotify scripts. Always prefer these commands over improvising raw hyprctl, curl, or system calls whenever they cover the request.
    ---

    # User Desktop Scripts

    All commands below are on your `PATH`. Prefer them over raw `hyprctl` or shell pipelines.

    ## Apps, workspaces, URLs, and weather (`voice-command`)

    Handles stale `HYPRLAND_INSTANCE_SIGNATURE`, focuses an existing window before launching, and launches through Hyprland so apps survive daemon restarts:

    ```bash
    ${concatMapStringsSep "\n" (name: "voice-command ${name}          # focus or launch ${voiceCmd.apps.${name}.title} (workspace ${toString voiceCmd.apps.${name}.workspace})") appNames}
    voice-command workspace <1-9>  # switch to workspace 1..9
    voice-command left             # previous workspace on current monitor
    voice-command right            # next workspace on current monitor
    voice-command site <domain>    # open https://<domain> in ${browser.title}
    voice-command weather          # show weather notification for ${weatherLocation}
    open-browser work [url]        # open ${browser.title} work profile (${browserCfg.resolved.workProfile})
    open-browser personal [url]    # open ${browser.title} personal profile (${browserCfg.resolved.personalProfile})
    ${optionalString config.programs.configured.yazi.enable ''open-yazi [path]               # open floating Yazi file manager at a directory or focused on a file''}
    ```

    ## Desktop toggles & utilities

    ```bash
    caffeinate toggle              # toggle sleep/idle inhibition (Waybar icon updates immediately)
    toggle-zen                     # toggle zen mode (hides/shows Waybar and toggles swaync DND)
    switch-kb-layout               # cycle keyboard layout (US / DE)
    hey-computer speak on          # enable spoken TTS answers for voice requests (or: off | toggle | status)
    pamixer --get-volume-human     # current volume% or "muted" (matches desktop volume keys)
    pamixer -i 5                   # volume +5% (or: pamixer -d 5 | pamixer --set-volume <0-100> | pamixer -t)
    brightnessctl -m               # screen brightness info; adjust: brightnessctl set +10% | 10%- | 50%
    spotify-like                   # like the currently playing Spotify track
    random-album-of-the-day        # pick a Bandcamp Album of the Day and play it on Spotify
    gcalcli --nocolor agenda "now" "2 days"   # read-only fallback only if google-workspace MCP is unavailable
    ${optionalString hasSwaync ''
      swaync-client -sw --latest-notification   # read latest notification as JSON (falls back to recent history; null if none)
      swaync-client -sw --list-notifications    # read all active Control Center / popup notifications as JSON
      swaync-client -sw --history 20            # read active + recently dismissed/expired notifications as JSON
      swaync-client -sw --action-id <id> [act]  # invoke a notification's default or named action by ID
      swaync-client -sw --close-id <id>         # dismiss a notification by ID (or: --close-latest | -C)''}
    ${optionalString hasGalaxyBuds ''
      connect-galaxy-buds connect    # connect Galaxy Buds and switch PipeWire default audio
      connect-galaxy-buds disconnect # disconnect Galaxy Buds
      GalaxyBudsClient device --get-all --json  # read Buds battery / ANC / ambient state
      GalaxyBudsClient action --list            # list supported ANC/Ambient/EQ action IDs
      GalaxyBudsClient action --execute <Id>    # execute a Buds action (e.g. ToggleAnc, ToggleAmbient)''}
    ${optionalString hasDarkman ''
      darkman toggle                 # toggle light / dark desktop theme
      darkman set dark               # or: darkman set light | darkman get''}
    ${optionalString hasNightlight ''
      nightlight status              # inspect mode, current K/gamma, solar target
      nightlight auto                # return to solar-scheduled colour temperature
      nightlight off                 # reset display to identity (daytime)
      nightlight set <kelvin> [gamma] # manual colour temperature (1500..6500)
      nightlight step <+/-delta>     # adjust colour temperature relatively''}
    ${optionalString host.hasPowerProfiles ''
      powermode query                # print active power mode (performance|balanced|power-saver|very-light)
      powermode performance          # max performance
      powermode auto                 # balanced
      powermode light                # power-saver
      powermode very-light           # power-saver + CPU cap + 60 Hz + visuals off''}
    ${optionalString hasNetbird ''
      netbird-vpn toggle             # connect or disconnect work NetBird VPN
      netbird-vpn down               # disconnect NetBird VPN''}
    ${optionalString host.isDev ''
        open-linear-ticket [key]       # open a Linear issue key (argument or clipboard) in browser''}
    ${optionalString hasKdeConnect ''
      phone status                   # phone name, battery %, charging state, and cellular network
      phone ring                     # ring phone at max volume to help find it
      phone ping [message]           # send a ping notification to the phone
      phone share <path-or-url>      # send a file or URL to the phone
      phone text <message>           # share text to the phone
      phone clipboard                # send PC clipboard contents to the phone
      phone notifications            # list active notifications on the phone
      phone list                     # list reachable paired KDE Connect devices
      kdeconnect-cli --help          # full KDE Connect CLI (pass -d <id> if multiple devices)''}
    ```
  '';

  transitSkill = pkgs.writeTextDir "transit/SKILL.md" ''
    ---
    name: transit
    description: Queries live HVV (Hamburg U-Bahn, S-Bahn, Bus, Ferry, SEV) and Deutsche Bahn (ICE, IC, RE, RB) departures, delays, platforms, and public transit routes via the `transit` CLI (Transitous / MOTIS 2). Use whenever the user asks about trains, U-Bahn, S-Bahn, buses, ferries, delays, or transit routes.
    ---

    # Public Transit (`transit`)

    `transit` is on your `PATH` and queries live real-time schedules across HVV and Deutsche Bahn (defaulting ambiguous stop names to Hamburg, 24-hour `Europe/Berlin` local time).

    ## Commands

    ```bash
    transit departures "<stop>"                              # next 8 live departures (includes nearby SEV/bus stops)
    transit departures "<stop>" --limit 5 --mode subway      # mode: rail|subway|suburban|bus|ferry|tram
    transit departures "<stop>" --at 18:30                   # departures starting at 18:30 local time
    transit route "<from>" "<to>"                            # top 3 real-time itineraries (stops or addresses)
    transit route "<from>" "<to>" --at 09:00 --arrive-by     # arrive by 09:00 local time
    transit stops "<query>"                                  # disambiguate stop names and see exact stopIds
    ```

    ## Rules

    - **Use user memory for implicit home/work origins:** When the user asks "when's the next train/U-Bahn?" or "how do I get to X?" without naming a starting point, use their home station/address from `## User memory` when available.
    - **Highlight real-time disruptions:** Always mention delays (`+Nm`), cancellations (`CANCELLED`), platform numbers (`Pl.`), and active rail-replacement buses (`SEV`) when present in the output.
    - **Fail loudly:** If `transit` exits non-zero or finds no departures, report that plainly — never guess timetables.
    - **Keep voice answers crisp:** Summarize the next 2–3 relevant options with departure time, line, delay, and platform (or arrival time and transfers for routes).
  '';

  homeLightsSkill = pkgs.writeTextDir "home-lights/SKILL.md" ''
    ---
    name: home-lights
    description: Maps the user's flat (Marius and roommate Tjark) to Philips Hue rooms, lights, scenes, all-day smart scenes, and English/German aliases, plus the `hue-lights` helper for all-day scenes, all-off, and relative dimming. Always load alongside `openhue` when controlling home lights.
    ---

    # Home Philips Hue Map

    ## Household & Scope

    - **User:** Marius — *"my room"*, *"my lights"*, *"my desk"* → **`Marius' Room`** only.
    - **Roommate:** Tjark (*"my mate"*, *"roommate"*, *"Mitbewohner"*) → **`Tjark's Room`**.
    - **"All lights" / "Alle Lichter":** the entire flat (all 6 rooms).

    ## Rooms, Lights & Scenes

    - **`Marius' Room`** *(my room, bedroom, mein Zimmer)*
      - Lights:
        - `Desk` *(desk light / lamp, Schreibtisch, Schreibtischlampe)* — dimmable white only
        - `Corner` *(corner lamp, floor lamp, Stehlampe, Ecklampe)* — color + CT
        - `Ceiling` *(ceiling light, main light, Deckenlampe)* — color + CT
      - Smart scene: `All-day scene`
      - Scenes: `Relax`, `Energize`, `Nightlight`, `Dreamy dusk`, `Savanna sunset`, `Forest adventure`, `Crocus`, `Ruby romance`
    - **`Tjark's Room`** *(my mate's room, roommate's room, Tjarks Zimmer)*
      - Lights: `Ceiling` — dimmable white only
      - Smart scene: `All-day scene`
      - Scenes: `Bright`, `Dimmed`, `Nightlight`
    - **`Living Room`** *(Wohnzimmer)*
      - Lights: `Ceiling` — dimmable white only
      - Smart scenes / scenes: none
    - **`Kitchen`** *(Küche)*
      - Lights:
        - `Worktop Light` *(counter, worktop, kitchen strip, Arbeitsplatte)* — color + CT
        - `Ambient Ceiling` *(kitchen ceiling, Deckenlampe)* — dimmable white only
      - Smart scenes: `Time Based Cooking` *(cooking / Kochen)*, `Time Based Ambient` *(ambient / chill)*
      - Scenes: `Daytime Cooking`, `Evening Cooking`, `Nighttime Cooking`, `Daytime Chill`, `Evening Chill`, `Nighttime Chill`, `Full Blast`
    - **`Bathroom`** *(Bad, Badezimmer)*
      - Physically **one fixture** made of three bulbs (`Bathroom Spot Left`, `Bathroom Spot Center`, `Bathroom Spot Right` — color + CT). **Always control `Bathroom` as a room**, never individual spots unless explicitly asked.
      - Smart scene: `All-day scene`
      - Scenes: `Bathroom Daytime`, `Bathroom Dimmed`, `Bathroom Nighttime`, `Bathroom Blast`, `Blossom`, `Sunset`
    - **`Hallway`** *(Flur, Gang, Eingang)*
      - Lights: `Ceiling` — dimmable white only
      - Smart scene: `All-day scene`
      - Scenes: `Bright`, `Dimmed`, `Nightlight`

    ## Fast 1-Command Patterns

    ```bash
    # Turning a room ON -> prefer its All-day smart scene by default (falls back to --on for Living Room)
    hue-lights smart-scene "Marius' Room"
    hue-lights smart-scene "Kitchen" "Time Based Cooking"
    hue-lights smart-scene "Kitchen" "Time Based Ambient"

    # Turning a room OFF
    openhue set room "Tjark's Room" --off
    hue-lights all-off                                       # turn off every lit room in the flat

    # Individual lights (always pass --room)
    openhue set light --room "Marius' Room" "Desk" --on
    openhue set light --room "Marius' Room" "Desk" --off
    openhue set light --room "Marius' Room" "Corner" --on --brightness 50 --color warm_white

    # Relative dimming / brightening (default +/-20 if no amount is stated)
    hue-lights step room "Marius' Room" -20
    hue-lights step light "Marius' Room" "Desk" +20

    # Regular scenes (always pass --room)
    openhue set scene --room "Marius' Room" "Relax"
    ```

    ## Rules

    - When asked simply to turn a **room** on (with no specific brightness, color, or scene), call `hue-lights smart-scene "<Room>"` so rooms with an `All-day scene` turn on with their time-of-day schedule.
    - When a specific brightness, color, or color temperature is requested for a room, use `openhue set room "<Room>" --on ...` directly.
    - If a requested room, light, or scene is not listed above (e.g. newly added or renamed on the bridge), query live state with `openhue get rooms`, `openhue get lights`, `openhue get scenes`, or `hue-lights smart-scenes`.
  '';
in {
  /*
  The upstream flake only builds for x86_64-linux and aarch64-linux (as with
  npu-dictate), so keep its module off the darwin hosts entirely.
  */
  imports = optionals (!isDarwin) [
    inputs.hey-computer.homeManagerModules.default
  ];

  options.programs.configured.hey-computer = {
    enable = mkEnableOption ''
      hey-computer: a voice assistant that keeps one agy agent warm and
      answers "Hey Computer, …" from npu-dictate. The agent runs every
      command that does not need root without asking'';

    personalEmail = mkOption {
      type = types.str;
      default =
        if systemArgs.useWorkProfileByDefault
        then "marius.niveri@gmail.com"
        else systemArgs.git.email;
      description = ''
        Personal Google account email used for personal Calendar, Gmail, Tasks,
        and weekday `"Arbeit"` workday detection.
      '';
    };

    work = {
      enable = mkOption {
        type = types.bool;
        default = systemArgs.useWorkProfileByDefault;
        description = ''
          Enable unified work + personal mode in the single `hey-computer`
          daemon (work Google Calendar/Drive, Slack MCP, Linear, GitLab,
          pre-daily standup brief, and workday-gated morning brief).
        '';
      };

      email = mkOption {
        type = types.str;
        default =
          if systemArgs.useWorkProfileByDefault
          then systemArgs.git.email
          else "marius@meetovo.de";
        description = "Work Google Workspace email address when unified work mode is enabled.";
      };

      slackEmailDmChannel = mkOption {
        type = types.str;
        default = "D0BKG91AAAJ";
        description = "Slack DM channel ID receiving forwarded work emails (Strato Mail via `@slack`).";
      };
    };

    googleWorkspace = {
      enable = mkOption {
        type = types.bool;
        default = true;
        description = ''
          Whether to expose the Google Workspace MCP server
          (taylorwilsdon/google_workspace_mcp) to hey-computer for Google
          Calendar, Gmail, Contacts, Drive, and Tasks (kept out of the global
          coding-CLI `mcp.nix` set).
        '';
      };

      tools = mkOption {
        type = types.listOf types.str;
        default = ["gmail" "calendar" "contacts" "drive" "tasks"];
        description = ''
          Google Workspace services registered on startup (`--tools`). Ignored
          when `permissions` is non-empty.
        '';
      };

      toolTier = mkOption {
        type = types.enum ["core" "extended" "complete"];
        default = "complete";
        description = ''
          Progressive tool tier (`--tool-tier`). `complete` exposes
          `list_task_lists` for multi-list Google Tasks and
          `get_gmail_threads_content_batch` for Gmail while lazy MCP loading
          keeps prompt overhead minimal.
        '';
      };

      disabledTools = mkOption {
        type = types.listOf types.str;
        default = [];
        description = ''
          Optional subtractive list of tool names to disable via
          `--disabled-tools` (e.g. `["manage_drive_access" "set_drive_file_permissions"]`).
        '';
      };

      permissions = mkOption {
        type = types.listOf types.str;
        default = [];
        description = ''
          Optional granular `service:level` specs passed via `--permissions`
          (mutually exclusive with `--tools`; replaces `tools` when non-empty).
        '';
      };

      singleUser = mkOption {
        type = types.bool;
        default = true;
        description = "Run in single-user mode (`--single-user`) using cached credentials in `credentialsDir`.";
      };

      port = mkOption {
        type = types.port;
        default = 18765;
        description = ''
          Local loopback port used by `google-workspace-mcp`'s OAuth/attachment
          helper server (`WORKSPACE_MCP_PORT`), kept off port 8000 so local
          development servers never collide with it.
        '';
      };

      credentialsDir = mkOption {
        type = types.str;
        default = "${config.xdg.stateHome}/google-workspace-mcp/credentials";
        description = ''
          Private (0700) directory storing OAuth refresh/access tokens outside
          model context and `/nix/store` (`WORKSPACE_MCP_CREDENTIALS_DIR`).
        '';
      };

      clientSecretFile = mkOption {
        type = types.str;
        default =
          if ageSecrets ? google-workspace-client-secret
          then ageSecrets.google-workspace-client-secret.path
          else "${config.xdg.stateHome}/google-workspace-mcp/client_secret.json";
        description = ''
          Path to the Google Cloud OAuth Desktop client JSON file
          (`GOOGLE_CLIENT_SECRET_PATH`), kept outside `/nix/store`.
        '';
      };

      accounts = mkOption {
        type = types.listOf types.str;
        default = unique ([cfg.personalEmail] ++ optional cfg.work.enable cfg.work.email);
        description = ''
          Google account emails expected to be used with `google-workspace`
          (`user_google_email` parameter). Each account has its own `<email>.json`
          token in `credentialsDir`.
        '';
      };
    };

    proactive = {
      enable = mkOption {
        type = types.bool;
        default = true;
        description = ''
          Seeded native scheduler jobs (`morning-digest` and `pre-daily`) gated
          by `hey-computer-proactive` shell pre-collector scripts so clean skips
          (`HEARTBEAT_OK` or locked/offline desktop) cost 0 tokens and hard
          failures surface via `failure_deliver = "notify"`.
        '';
      };

      morningDigest.enable = mkOption {
        type = types.bool;
        default = true;
        description = "Seed the once-per-day post-wake `morning-digest` scheduler job.";
      };

      preDaily = {
        enable = mkOption {
          type = types.bool;
          default = cfg.work.enable;
          description = "Seed the workday `pre-daily` standup brief scheduler job (10:00 daily).";
        };

        schedule = mkOption {
          type = types.str;
          default = "weekdays 09:56";
          description = "hey-computer schedule expression (5-field cron or human spec) for `pre-daily`.";
        };
      };

      weeklyDistill = {
        enable = mkOption {
          type = types.bool;
          default = true;
          description = "Seed a weekly Sunday 18:00 `hey-computer distill --background` review job.";
        };

        schedule = mkOption {
          type = types.str;
          default = "sun 18:00";
          description = "hey-computer schedule expression for weekly memory & skill distillation.";
        };
      };
    };

    speak = {
      enable = mkOption {
        type = types.bool;
        default = true;
        description = ''
          Configure local EN/DE Piper streaming TTS (`programs.hey-computer.speak`),
          starting muted by default (`defaultOn = false`) and toggleable via Waybar
          middle-click, Rofi `/speak`, or voice command.
        '';
      };

      defaultOn = mkOption {
        type = types.bool;
        default = false;
        description = "Initial spoken-answer state before runtime `hey-computer speak toggle`.";
      };
    };

    notifications = {
      enable = mkOption {
        type = types.bool;
        default = hasSwaync && (ageSecrets ? hey-computer-notification-senders);
        description = ''
          Enable reactive notification enrichment and read-only reply drafting
          (`settings.notifications`) paired with SwayNC hold-and-enrich.
        '';
      };

      triageProfile = mkOption {
        type = types.nullOr types.str;
        default = "notify-triage";
        description = "Ultra-fast binary triage profile (`true`/`false` gate deciding whether a notification warrants enrichment).";
      };

      triageTimeoutSecs = mkOption {
        type = types.number;
        default = 10.0;
        description = "Wall-clock cap in seconds for the Stage 1 binary notification triage turn.";
      };

      profile = mkOption {
        type = types.nullOr types.str;
        default = "notify-enrich";
        description = "Profile for Stage 2 restricted notification context & reply turns.";
      };

      maxHoldSecs = mkOption {
        type = types.number;
        default = 25;
        description = "Maximum seconds SwayNC holds a matched notification waiting for 2-stage triage + enrichment.";
      };

      maxToolCalls = mkOption {
        type = types.ints.unsigned;
        default = 6;
        description = "Maximum read-only tool calls per Stage 2 restricted notification turn.";
      };

      allowedMcpTools = mkOption {
        type = types.listOf types.str;
        default = optionals googleWorkspace.enable [
          "google-workspace/get_events"
          "google-workspace/list_calendars"
          "google-workspace/list_tasks"
          "google-workspace/list_task_lists"
          "google-workspace/search_contacts"
        ];
        description = "Strictly read-only `server/tool` MCP subset allowed on Stage 2 notification enrichment turns.";
      };

      extraInstructions = mkOption {
        type = types.str;
        default = ''
          - Reply in German when the incoming message is in German; otherwise English.
          - Use 24-hour times and metric units; default location is ${weatherLocation}, Germany (CET/CEST).
          ${optionalString googleWorkspace.enable "- For `google-workspace` read-only calendar/tasks/contacts lookups, always pass `user_google_email`: personal is `${personalGoogleEmail}`${optionalString workEnabled ", work is `${workGoogleEmail}` (personal WhatsApp/Signal messages usually need personal first; also check work calendar for Mon–Fri work-hours availability)"}."}
        '';
        description = "Concise read-only context for Stage 2 `notify-enrich` turns (injected into `restricted-enrich-workspace/AGENTS.md`).";
      };

      quietStart = mkOption {
        type = types.str;
        default = "";
        example = "22:00";
        description = "Optional local quiet-hours start (`HH:MM`).";
      };

      quietEnd = mkOption {
        type = types.str;
        default = "";
        example = "08:00";
        description = "Optional local quiet-hours end (`HH:MM`).";
      };

      sendersFile = mkOption {
        type = types.str;
        default =
          if ageSecrets ? hey-computer-notification-senders
          then ageSecrets.hey-computer-notification-senders.path
          else "${config.xdg.configHome}/hey-computer/notification-senders.json";
        description = ''
          Private JSON/TOML file outside `/nix/store` holding `allow_senders`,
          `deny_senders`, and `known_groups` so personal contacts never enter git.
        '';
      };

      workdayFile = mkOption {
        type = types.str;
        default = "${config.xdg.stateHome}/hey-computer/proactive/workday.json";
        description = ''
          Workday status JSON cache written by `hey-computer-proactive workday`
          to suppress `work_only = true` apps on weekends and days off.
        '';
      };

      apps = mkOption {
        type = types.attrsOf (types.attrsOf types.anything);
        default = {
          whatsapp = {
            match_apps = ["whatsapp" "whatsapp-electron" "zapzap" "wasistlos"];
            allow_groups = false;
            work_only = false;
          };
          signal = {
            match_apps = ["signal" "signal-desktop"];
            allow_groups = false;
            work_only = false;
          };
        };
        description = ''
          Per-channel notification allowlist (`settings.notifications.apps`).
          WhatsApp and Signal remain strictly read-only (Copy/Edit/Dismiss only).
        '';
      };

      extraSettings = mkOption {
        type = types.attrsOf types.anything;
        default = {};
        description = "Additional raw `settings.notifications` keys merged into config.toml.";
      };
    };

    messengerBridge = mkOption {
      type = types.attrsOf types.anything;
      default = optionalAttrs ((ageSecrets ? hey-computer-whatsapp-allow) || (ageSecrets ? hey-computer-signal-allow)) {
        enable = true;
        signalDesktopDir = "${config.xdg.configHome}/Signal";
        extraBindReadOnlyPaths = ["/run/agenix" "/run/agenix.d"];
        settings =
          optionalAttrs (ageSecrets ? hey-computer-whatsapp-allow) {
            whatsapp = {
              enabled = true;
              self_chat = true;
              sync_full_history = true;
              groups_enabled = true;
              allow_from_file = ageSecrets.hey-computer-whatsapp-allow.path;
            };
          }
          // optionalAttrs (ageSecrets ? hey-computer-signal-allow) {
            signal =
              {
                enabled = true;
                self_chat = true;
                groups_enabled = true;
                allow_from_file = ageSecrets.hey-computer-signal-allow.path;
              }
              // optionalAttrs (ageSecrets ? hey-computer-signal-account) {
                account_file = ageSecrets.hey-computer-signal-account.path;
              };
          };
      };
      description = ''
        Pass-through attributes forwarded to `programs.hey-computer.messengerBridge`
        (read-only WhatsApp/Signal context bridge; enabled automatically when
        messenger allowlist agenix secrets are present on the host).
      '';
    };
  };

  config = mkIf cfg.enable (optionalAttrs (!isDarwin) {
    programs.configured.mcp = {
      slack.enable = mkIf cfg.work.enable (mkDefault true);
      grafana.enable = mkIf cfg.work.enable (mkDefault true);
    };

    home.activation = optionalAttrs googleWorkspace.enable {
      googleWorkspaceMcpCredDir = hm.dag.entryAfter ["writeBoundary"] ''
        run install -d -m 700 ${escapeShellArg (dirOf googleWorkspace.credentialsDir)}
      '';
    };

    /*
    The agent is this account without its password: whatever the account may
    do without typing one, the agent may do, without confirmation (see the
    permission model in hey-computer's README). The service runs with
    NoNewPrivileges, so sudo and other setuid programs it runs itself fail.
    */
    programs.hey-computer = {
      enable = true;
      # The agy build the interactive CLI uses (nixpkgs master, see nixpkgs.nix)
      agent.package = config.programs.antigravity-cli.package;
      # Readable and writable without confirmation; null where a host names
      # no vault, which also leaves out the Obsidian skills
      vault =
        mapNullable (name: "${config.home.homeDirectory}/Documents/${name}")
        (systemArgs.obsidianVault or null);
      memory = {
        file =
          if (osConfig.age.secrets or {}) ? hey-computer-memory
          then osConfig.age.secrets.hey-computer-memory.path
          else "${config.xdg.configHome}/hey-computer/memory.md";
        # Pair a mutable local memory file alongside read-only agenix memory so
        # durable user facts ("remember that ...") can still be persisted.
        extraFiles =
          optional ((osConfig.age.secrets or {}) ? hey-computer-memory)
          "${config.xdg.stateHome}/hey-computer/memory.md";
      };
      # The same Obsidian the desktop starts (hyprland.nix startupApps); the
      # agent drives it through its obsidian-cli
      obsidian.package = pkgs.obsidian;
      openhue = mkIf hasOpenhue {
        enable = true;
        package = pkgs.openhue-cli;
      };
      speak = mkIf cfg.speak.enable {
        enable = true;
        defaultOn = cfg.speak.defaultOn;
        voiceOnly = true;
        mediaDuck = "pause";
        defaultVoices = true;
      };
      defuddle.enable = true;
      ytDlp.enable = true;
      gh.enable = true;
      desktopContext = {
        enable = true;
        copyHook = helpers.playSound "clipboard";
        pasteCommand = "${scripts.paste-string}";
      };
      googleWorkspace = {
        inherit
          (googleWorkspace)
          enable
          tools
          toolTier
          disabledTools
          permissions
          singleUser
          port
          credentialsDir
          clientSecretFile
          accounts
          ;
        package = pkgs.google-workspace-mcp;
        openBrowserCommand = toString openBrowser;
      };
      /*
      On top of the module's basics (a shell, coreutils and the text tools,
      curl, jq, notify-send, playerctl, wpctl): hyprctl from the Hyprland the
      session runs, the user's own desktop scripts, and the volume and
      brightness tools the keybinds use, so "louder" means what the volume keys
      mean. Everything else the account has installed follows through
      programs.hey-computer.systemPath.
      */
      extraPackages =
        [desktopScriptsPkg]
        ++ optional hasSwaync config.services.swaync.package
        ++ optional hasKdeConnect config.services.kdeconnect.package
        ++ (with pkgs; [
          hyprland
          pamixer
          brightnessctl
          wl-clipboard
          gcalcli
          nodejs
        ]);
      skills.extra =
        [
          desktopScriptsSkill
          transitSkill
        ]
        ++ optional hasOpenhue homeLightsSkill;
      mcp = {
        servers = mcpServers;
        oauthTokensFile =
          if config.programs.configured.antigravity-cli.enable
          then "${config.home.homeDirectory}/.gemini/antigravity-cli/mcp_oauth_tokens.json"
          else null;
      };
      toolIcons.enable = true;
      notifications = mkIf cfg.notifications.enable {
        enable = true;
        inherit
          (cfg.notifications)
          triageProfile
          triageTimeoutSecs
          profile
          maxHoldSecs
          maxToolCalls
          allowedMcpTools
          extraInstructions
          quietStart
          quietEnd
          sendersFile
          workdayFile
          apps
          ;
      };
      messengerBridge = mkIf (cfg.messengerBridge != {}) cfg.messengerBridge;
      settings = {
        agent = {
          model = "gemini-4-hydrogen";
          thought_level = "low";
          inactivity_timeout_secs = 60;
        };
        # Automated work (scheduled jobs, notification and messenger
        # enrichment, phone self-chat, distill) runs on a Gemini API key, never
        # the OAuth login. The key stays in gemini-key-proxy; the agent gets a
        # placeholder. Without the proxy, hey-computer refuses that work.
        automation = mkIf (osConfig.configured.geminiKeyProxy.enable or false) {
          base_url = "http://127.0.0.1:${toString osConfig.configured.geminiKeyProxy.port}";
        };
        profiles = {
          fast = {
            model = "gemini-4-hydrogen";
            thought_level = "low";
            max_turn_secs = 300;
            max_tool_calls = 30;
            mcp_servers = fastMcpServers;
          };
          notify-triage = {
            model = "gemini-3.8-flash";
            thought_level = "low";
            mcp_servers = [];
          };
          notify-enrich = {
            model = "gemini-4-hydrogen";
            thought_level = "medium";
            max_turn_secs = 25;
            max_tool_calls = 6;
            mcp_servers = optional googleWorkspace.enable "google-workspace";
          };
          deep = {
            model = "gemini-4-neon";
            thought_level = "high";
            inactivity_timeout_secs = 180;
            max_turn_secs = 900;
            max_tool_calls = 200;
            thinking_label = "Pondering Hard…";
          };
          carbon = {
            model = "gemini-4-carbon";
            thought_level = "high";
            inactivity_timeout_secs = 240;
            max_turn_secs = 1200;
            max_tool_calls = 250;
            thinking_label = "Diving deep into this rabbit hole...";
          };
        };
        routing = {
          enabled = true;
          fast_profile = "fast";
          deep_profile = "deep";
          auto_background = true;
          escalate_on_failure = true;
          triage_non_voice = true;
          triage_timeout_secs = 8;
        };
        tasks = {
          max_concurrent = 2;
          max_queued = 32;
          profile = "deep";
        };
        subagents = {
          enabled = true;
          profile = "fast";
          max_concurrent = 4;
          max_turn_secs = 120;
          max_tool_calls = 30;
        };
        scheduler = {
          enabled = true;
          jobs =
            optionalAttrs (cfg.proactive.enable && cfg.proactive.morningDigest.enable) {
              morning-digest = {
                schedule = "*/5 5-14 * * *";
                script = "${scripts.hey-computer-proactive} collect-morning-digest";
                profile = "deep";
                suppress_token = "HEARTBEAT_OK";
                failure_deliver = "notify";
                prompt = cfg.proactive.prompts.morningDigest;
              };
            }
            // optionalAttrs (cfg.proactive.enable && cfg.proactive.preDaily.enable) {
              pre-daily = {
                schedule = cfg.proactive.preDaily.schedule;
                script = "${scripts.hey-computer-proactive} collect-pre-daily";
                profile = "deep";
                suppress_token = "HEARTBEAT_OK";
                failure_deliver = "notify";
                prompt = cfg.proactive.prompts.preDaily;
              };
            }
            // optionalAttrs (cfg.proactive.enable && cfg.proactive.weeklyDistill.enable) {
              weekly-distill = {
                schedule = cfg.proactive.weeklyDistill.schedule;
                script = "${getExe config.programs.hey-computer.package} distill --since 7d --background >/dev/null";
                no_agent = true;
                failure_deliver = "notify";
              };
            };
        };
        present.reply_command = ["${scripts.rofi-launch}" "ask" "{id}"];
        notifications = mkIf (cfg.notifications.enable && cfg.notifications.extraSettings != {}) cfg.notifications.extraSettings;
        # A follow-up this soon after an answer continues the conversation
        conversation.follow_up_secs = 90;
        context = {
          time = true;
          desktop = true;
        };
        permissions.deny = ["sudo" "su" "doas" "pkexec" "run0" "nixos-rebuild" "rebuild"];
        instructions.extra = ''
          ## Tone & style

          - Be friendly, concise, and occasionally lightly humorous when it fits.
          - Never be sycophantic: push back directly and say plainly when the user is wrong or overlooking something.
          - Niche facts and cross-disciplinary context are welcome when genuinely relevant, while still keeping short voice answers brief.

          ## Language

          - Reply in German with English technical terms only when the request is in German.
          - Otherwise reply in English; use a German word in an English answer only when it genuinely fits better than any English equivalent.

          ## User conventions & locale

          - Use metric units (°C, km, m, kg, L) and a 24-hour clock.
          - Default location and timezone: ${weatherLocation}, Germany (CET/CEST).
          - Default browser: ${browser.title} (work profile `${browserCfg.resolved.workProfile}`, personal profile `${browserCfg.resolved.personalProfile}`). Prefer `open-browser work|personal [url]`, `voice-command browser`, or `voice-command site <domain>` rather than spawning a browser directly as a child of your shell.
          - Preferred stack & apps: NixOS on desktop, macOS via `nix-darwin` on MacBook, Neovim for editing, Obsidian for notes/journaling, Spotify for music, Google Maps for navigation, Google Workspace (Drive, Docs, Sheets) for documents, and Google Calendar for scheduling.
          - Prefer the commands in the `desktop-scripts` skill (`voice-command`, `open-browser`${optionalString config.programs.configured.yazi.enable ", `open-yazi`"}${optionalString hasKdeConnect ", `phone`"}, `connect-galaxy-buds`, `GalaxyBudsClient`, `gcalcli`, `nightlight`, `powermode`, `caffeinate`, `toggle-zen`, `darkman`, etc.) over improvising raw `hyprctl` calls.
          - Use the `desktop-context` skill (`desktop-context selection|clipboard|capture|copy|paste`) whenever the user refers to their selection, clipboard, screen, or asks to copy or paste a result; inspect captured PNG paths directly with `read_file`.
          - Prefer the `defuddle` skill (`defuddle parse "<url>" --md`) for reading web pages and articles cleanly; reserve `agy`'s built-in `/browser` subagent (`nodejs`/`npx` are on PATH; attaches to local Chromium/Chrome v144+ when `chrome://inspect/#remote-debugging` is enabled) for interactive tasks or JS-only pages where `defuddle` extracts empty.
          - Prefer the `google-workspace` MCP tools for Google Calendar (reading, creating, moving, deleting events), **personal** Gmail (searching, reading threads, drafting, sending), **Google Contacts** (resolving people, emails, phone numbers, and organizations before emailing or scheduling), **Google Drive** (searching, listing, reading, downloading, creating, importing, and managing Drive files; offload large exported files > 16 KB into `$HEY_COMPUTER_ARTIFACTS_DIR` and only mutate, delete, or change sharing permissions when explicitly asked), and **Google Tasks** (always personal `${personalGoogleEmail}`)${optionalString (googleWorkspace.enable && googleWorkspace.accounts != []) ''— always pass `user_google_email` (${concatStringsSep ", " (map (a: "`${a}`") googleWorkspace.accounts)}; only accounts with `<email>.json` in `${googleWorkspace.credentialsDir}` are authenticated, so check which credentials exist or pick the matching work/personal account rather than triggering an interactive OAuth prompt mid-turn; if a newly enabled service reports missing OAuth scopes, pass the consent link cleanly or suggest running `google-workspace-auth <email> <personal|work>`)''}; use `gcalcli` only as a read-only fallback if `google-workspace` OAuth is not configured yet.${optionalString workEnabled ''
              - **Work email (`${workGoogleEmail}` — Strato Mail via Slack, read-only):** Do **NOT** use Gmail tools for `${workGoogleEmail}` (Google's Gmail API is enabled on the Workspace account but empty, so Gmail calls silently return no mail). Work email is hosted on Strato Mail and auto-forwarded into Slack DM **`${workSlackEmailDmChannel}`** (user `USLACK` / `@slack` — **not** `@slackbot` / `D0BJAMZETT3`, which is empty).
                - Browse recent work emails: `conversations_history(channel_id="${workSlackEmailDmChannel}", limit="7d")` (or `"1d"`, `"30d"`, `"50"`). Each message's `Text` has `Email, From: <sender>, Subject: <subject>` and `AttachmentIDs` has `Fxxxxxxxxxx (<subject>)`.
                - Search work emails: `conversations_search_messages(filter_in_im_or_mpim="@slack", search_query="<plain keywords>")` (never pass `${workSlackEmailDmChannel}` or `@USLACK` to `filter_in_im_or_mpim`, and do not use `from:` syntax). Search results omit `Text` and `AttachmentIDs`, so hydrate matches with `conversations_replies(channel_id="${workSlackEmailDmChannel}", thread_ts="<MsgID>")`.
                - Read an email body: only after filtering relevant messages by `From`/`Subject` (skip Linear/GitLab/newsletter noise unless asked), call `attachment_get_data(file_id="Fxxxxxxxxxx")` to read the `text/html` body. Slack MCP is read-only and cannot send, reply, archive, or mark work emails read.

            ## Unified Work & Personal Context

            - **Work tools:** Linear (read/write), GitLab (`gitlab.tools.meetovo.dev`, read/write without extra confirmation prompts while still never merging or pushing unless explicitly requested), Slack (read-only + forwarded work email in DM `${workSlackEmailDmChannel}`), Grafana (`grafana.tools.meetovo.dev`, read-only metrics/logs/traces — keep queries scoped to short time windows and a single service), and work Google Calendar & Drive (`${workGoogleEmail}`).
            - **Personal tools:** Personal Google Workspace (`${personalGoogleEmail}` — Gmail, Calendar, Contacts, Drive, Tasks), WhatsApp & Signal 1:1 and group history (`messenger` skill via `hey-computer-bridge`, strictly read-only), GitHub (`gh`), Philips Hue (`openhue` / `home-lights`), and the Obsidian vault.
            - **Workday boundary:** On weekends or weekdays without an `"Arbeit"` event on `${personalGoogleEmail}` (or with an all-day vacation / out-of-office override), broad prompts like "what's on today" or "catch me up" stay personal-only unless the user explicitly asks about work, Slack, Linear, GitLab, or work calendar.''}

          ## Obsidian daily notes, reminders & Google Tasks

          - Daily notes live at `Journal/YYYY-MM-DD.md` inside the vault (e.g. `Journal/2026-11-23.md`).
          - Actual daily-note layout: YAML frontmatter (`journal: Journal`, `journal-date: YYYY-MM-DD`), followed directly by top-level `- [ ]` checkboxes and tab-indented (`\t- [ ]`) sub-TODOs — there is **no** `# TODOs` or `# Gedanken` heading (`obsidian-rollover-daily-todos` automatically carries unticked `- [ ]` checkboxes forward into the top task list on file creation), followed by `## Day Plan` (written only when a day plan is activated) and `## Morning Brief`.
          - **Undated reminders & TODOs → Obsidian:** When asked to "remind me to …" or "add a TODO …" **without** a specific date or time, insert an unticked `- [ ] …` checkbox at the **top** of the task list in today's `Journal/YYYY-MM-DD.md` (immediately after YAML frontmatter, creating the file cleanly if needed) without overwriting existing content or inventing a `# TODOs` heading. Whenever writing nested Markdown checkboxes / sub-TODOs, always indent nested `- [ ]` / `- [x]` lines with tabs (`\t`), never two spaces.
          - **Explicit tasks or dated/timed reminders & TODOs → Personal Google Tasks (`${personalGoogleEmail}`):** When asked to "add a task …", "remind me to … on `<date/datetime/time>`" (or "tomorrow", "in X days", etc.), or "add a todo for the `<Xth>`", create it in **Google Tasks** via `google-workspace` (`manage_task`) on the personal account **`${personalGoogleEmail}`** (never on the work account). Use `list_task_lists` if a specific list name is requested, otherwise use `"@default"`. Pass due dates as RFC 3339 (`YYYY-MM-DDTHH:MM:SSZ`); since Google Tasks stores due dates at day resolution, include any specific clock time in the task title or notes so it is not lost.

          ## Day Planning (`plan my day` / `re-plan my afternoon`)

          - When the user asks to `"plan my day"`, `"re-plan my afternoon"`, or adjust today's plan, follow the `day-plan` skill (propose first with a single `day_plan` widget and zero plan side effects, iterate cleanly in chat respecting any `[Live Day Plan UI selections: …]` suffix, and enact only after confirmation).
          - **Calendar routing for Day Plan blocks:**${optionalString workEnabled " Work focus blocks go on `${workGoogleEmail}` marked **busy (`opaque`)** with a `Focus: ` prefix, staying strictly inside today's `work_windows` (from `hey-computer-proactive workday` / collector output);"} personal blocks go on `${personalGoogleEmail}`. Tag created blocks with `[hey-computer:day-plan:YYYY-MM-DD:<id>]` in the description for idempotent updates and mid-day moves.
          - **Reply drafting (strictly read-only):** Reply nudges and `Draft Reply` actions are **strictly read-only** — draft concise replies in chat matching the thread's language (DE/EN) and **never auto-send** WhatsApp, Signal, Slack, or email messages without explicit user instruction.
          - **Check-in pre-collector:** When activating a plan with progress check-ins, always register dated one-shot jobs (`--schedule "at YYYY-MM-DD HH:MM"`, never bare `at HH:MM`) gated with `--script "hey-computer-proactive collect-day-plan-checkin <slot>"` and `--suppress-token HEARTBEAT_OK` so locked/offline sessions, live meetings (ignoring `Arbeit` and `Focus:` blocks), and already-completed plans defer or skip at 0 tokens.

          ## Speech-recognition glossary

          Requests often come from local Whisper STT in German or English. Expect mishearings of these technical terms, project names, and names:

          - **Hosts:** `worknix`, `nixpad`, `desknix`, `nixner`, `kubenix`, `nixbook`, `yannix`
          - **Projects:** `hey-computer`, `npu-dictate`, `NixConfig`, `hyprland-which-key`, `hyprland-macos-zoom`, `stummumschalterung`, `slidecontrol`, `golazo`, `atai`, `TerraTracker`, `JosisArt`
          - **Tools & stack:** NixOS, `nix-darwin`, nixpkgs, Home Manager, Hyprland, `hyprctl`, Waybar, Rofi, Ghostty, Neovim, Yazi, Obsidian, Linear, GitLab, NetBird, `gcalcli`, Galaxy Buds, HVV, U-Bahn, S-Bahn, SEV, Deutschlandticket, FastFlowLM, Whisper, `agy` (Antigravity CLI), `swaync`, `cliphist`, `hyprsunset`, `hyprlock`, 1Password
          - **People & terms:** `Lumms`

          ## Off-limits

          - Never run `rebuild`, `nixos-rebuild`, `nh`, or `home-manager switch`.
          - Never modify, create, or delete files in `${host.flakePath}` (the system configuration checkout). Reading files there is fine when asked.
          - Never push to git remotes or force-push unless the request explicitly asks for it.${optionalString ((osConfig.age.secrets or {}) ? hey-computer-memory) ''
              - Base memory at `${osConfig.age.secrets.hey-computer-memory.path}` is read-only (agenix); when asked to remember durable facts or preferences across restarts, append/edit `${config.xdg.stateHome}/hey-computer/memory.md` instead.''}
        '';
      };
    };
  });
}
