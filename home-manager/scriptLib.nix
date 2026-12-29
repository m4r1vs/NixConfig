/*
Helpers passed to every script file as `helpers` (see makeScripts.nix).
Lives outside scripts/ so it isn't picked up as a script itself.
*/
{
  pkgs,
  config,
  systemArgs ? null,
}: let
  inherit (pkgs) lib;

  /*
  Like writeShellApplication (runtimeInputs, strict bash, build-time
  shellcheck), but $out is the script file itself rather than $out/bin/name,
  so it can be interpolated as "${scripts.foo}" like writeShellScript.
  */
  mkScript = {
    name,
    text,
    runtimeInputs ? [],
    bashOptions ? ["errexit" "nounset" "pipefail"],
    excludeShellChecks ? [],
  }:
    pkgs.writeTextFile {
      inherit name;
      executable = true;
      text = ''
        #!${pkgs.runtimeShell}
        ${lib.concatMapStringsSep "\n" (option: "set -o ${option}") bashOptions}
        ${lib.optionalString (runtimeInputs != []) ''
          export PATH="${lib.makeBinPath runtimeInputs}:$PATH"
        ''}
        ${text}
      '';
      checkPhase = ''
        runHook preCheck
        ${pkgs.stdenv.shellDryRun} "$target"
        ${lib.optionalString pkgs.shellcheck-minimal.compiler.bootstrapAvailable ''
          ${lib.getExe pkgs.shellcheck-minimal} --severity=warning ${
            lib.optionalString (excludeShellChecks != [])
            "--exclude ${lib.concatStringsSep "," excludeShellChecks}"
          } "$target"
        ''}
        runHook postCheck
      '';
      meta.mainProgram = name;
    };

  # Same as mkScript, but keeps today's writeShellScript semantics (no set -euo)
  mkLegacyScript = args: mkScript ({bashOptions = [];} // args);

  # darwin has no configured.system-sounds, hence the attrByPath
  sounds = lib.attrByPath ["configured" "system-sounds"] {enable = false;} config;

  # "" or a backgrounded mpv call playing the given system sound
  playSound = kind:
    lib.optionalString (sounds.enable && (sounds.${kind}.enable or false))
    "${lib.getExe pkgs.mpv} --no-video --no-config --no-terminal --volume=80 ${sounds.${kind}.soundFile} >/dev/null 2>&1 &";

  isDarwin = lib.attrByPath ["configured" "host" "isDarwin"] pkgs.stdenv.isDarwin config;
  isWSL = lib.attrByPath ["configured" "host" "isWSL"] false config;

  # Clipboard commands of the active session, so scripts don't need `eval`
  clipboard =
    if isDarwin
    then {
      # Without a UTF-8 locale, which skhd and launchd agents lack, they mangle
      # emojis and umlauts. `env` because some scripts run this without a shell.
      copy = "/usr/bin/env LC_ALL=en_US.UTF-8 /usr/bin/pbcopy";
      paste = "/usr/bin/env LC_ALL=en_US.UTF-8 /usr/bin/pbpaste";
    }
    else if isWSL
    then {
      copy = "${pkgs.win32yank}/bin/win32yank.exe -i --crlf";
      paste = "${pkgs.win32yank}/bin/win32yank.exe -o --lf";
    }
    else {
      copy = "${pkgs.wl-clipboard}/bin/wl-copy";
      paste = "${pkgs.wl-clipboard}/bin/wl-paste -n";
    };

  openUrl =
    if isDarwin
    then "/usr/bin/open"
    else if isWSL
    then "/run/current-system/sw/bin/xdg-open"
    else "${pkgs.xdg-utils}/bin/xdg-open";

  /*
  Shell helpers for logic that several scripts share. Each one is a string
  to interpolate into a script's text, in one of two shapes:
  - a command (waybarSignal, menubarSignal, wakeHeyComputerWatcher) that never
    fails, so it is safe anywhere, including `sh -c` strings and strict scripts;
  - a block of bash function definitions (hyprEnv, keyringState, …), to
    interpolate once before the functions are called. Functions keep the
    names the scripts already used.
  Both work in strict mkScript scripts and in plain writeShellScript ones:
  tools are absolute store paths (no runtimeInputs needed), a lookup that
  finds nothing returns 0 (only functions documented to report a failure
  return non-zero), and the attributes are lazy, so a script only pulls in
  the packages of the helpers it uses (several are Linux-only).
  */

  /*
  The next two find the running Hyprland for hyprctl, exporting
  HYPRLAND_INSTANCE_SIGNATURE, and leave it as it was when none runs.
  hyprEnv defines ensure_hypr_env, for scripts started outside the session
  (systemd units, timers): only when the variable is unset, it takes the
  first instance.
  */
  hyprEnv =
    # bash
    ''
      ensure_hypr_env() {
        if [ -z "''${HYPRLAND_INSTANCE_SIGNATURE:-}" ]; then
          local sig
          sig=$(${pkgs.hyprland}/bin/hyprctl instances -j 2>/dev/null | ${pkgs.jq}/bin/jq -r '.[0].instance // empty' || true)
          if [ -n "$sig" ]; then
            export HYPRLAND_INSTANCE_SIGNATURE="$sig"
          fi
        fi
      }
    '';

  # Defines use_live_hyprland_instance, for long-running services whose
  # signature may name a Hyprland that is gone: keeps it if that one still
  # runs, else takes the one on WAYLAND_DISPLAY, else the first
  hyprLiveInstance =
    # bash
    ''
      use_live_hyprland_instance() {
        local instances sig
        instances=$(${pkgs.hyprland}/bin/hyprctl instances -j 2>/dev/null) || return 0
        sig=$(${pkgs.jq}/bin/jq -r --arg sig "''${HYPRLAND_INSTANCE_SIGNATURE:-}" --arg wl "''${WAYLAND_DISPLAY:-}" \
          '(map(select(.instance == $sig)) + map(select(.wl_socket == $wl)) + .)[0].instance // empty' <<<"$instances" 2>/dev/null || true)
        if [ -n "$sig" ]; then
          export HYPRLAND_INSTANCE_SIGNATURE="$sig"
        fi
      }
    '';

  /*
  Sends a signal to Waybar, e.g. "RTMIN+8" to refresh the custom module with
  `signal = 8`, or "SIGUSR2" to reload its style. Waybar runs as `waybar` or,
  wrapped, `.waybar-wrapped` (15 characters, the most a process name keeps);
  matching the whole name spares waybar-mpris, which a signal it does not
  handle would kill (and Waybar then restarts the media module).
  */
  waybarSignal = signal: "${pkgs.procps}/bin/pkill -${signal} -x 'waybar|\\.waybar-wrapped' || true";

  # Its macOS counterpart: refreshes the menu bar items with `signal = <number>`
  menubarSignal = signal: "${pkgs.darwin-shims}/bin/darwin-shims menubar signal ${toString signal} >/dev/null 2>&1 || true";

  # Wakes `waybar-hey-computer watch`, so the module shows a change at once
  wakeHeyComputerWatcher = "${pkgs.procps}/bin/pkill -USR1 -f 'waybar-hey-computer watch' 2>/dev/null || true";

  /*
  Defines keyring_state, which prints whether the default Secret Service
  collection is `unlocked`, `locked` or `unknown` (no reply, D-Bus error).
  It always returns 0; each caller decides what `unknown` means.
  */
  keyringState =
    # bash
    ''
      keyring_state() {
        local reply
        reply=$(${pkgs.dbus}/bin/dbus-send --print-reply --dest=org.freedesktop.secrets \
          /org/freedesktop/secrets/aliases/default \
          org.freedesktop.DBus.Properties.Get \
          string:org.freedesktop.Secret.Collection \
          string:Locked 2>/dev/null || true)
        case "$reply" in
          *"boolean false"*) printf 'unlocked\n' ;;
          *"boolean true"*) printf 'locked\n' ;;
          *) printf 'unknown\n' ;;
        esac
      }
    '';

  /*
  Defines time_greeting, which prints the `text` of the first slot whose
  hours [from, to) contain the current hour, and `night` outside all of them.
  */
  timeGreeting = {
    slots,
    night,
  }:
  # bash
  ''
    time_greeting() {
      local hour
      hour=$((10#$(${pkgs.coreutils}/bin/date +%H)))
      ${lib.concatMapStringsSep "\n  " (slot: "if (( hour >= ${toString slot.from} && hour < ${toString slot.to} )); then printf '%s' ${lib.escapeShellArg slot.text}; return 0; fi") slots}
      printf '%s' ${lib.escapeShellArg night}
    }
  '';

  # Defines rasi_escape, pango_escape, set_placeholder, and set_message for
  # rofi script modes
  rofiPlaceholder =
    # bash
    ''
      rasi_escape() {
        printf '%s' "$1" | ${pkgs.gnused}/bin/sed 's/\\/\\\\/g; s/"/\\"/g'
      }

      set_placeholder() {
        printf '\000theme\037entry { placeholder: "%s"; }\n' "$(rasi_escape "$1")"
      }

      pango_escape() {
        printf '%s' "$1" | ${pkgs.coreutils}/bin/tr '\r\n' '  ' | ${pkgs.gnused}/bin/sed 's/&/\&amp;/g; s/</\&lt;/g; s/>/\&gt;/g'
      }

      set_message() {
        printf '\000message\037%s\n' "$(pango_escape "$1")"
      }
    '';

  /*
  Icons of the menu rows below: a Nerd Font glyph for rofi, and the SF Symbol
  and tile color that DarwinShims draws like an app icon. A color is one of its
  names, or primary/secondary for the current theme.
  */
  rofiIcons = let
    icon = glyph: symbol: color: {inherit glyph symbol color;};
  in {
    # Hey Computer
    typed = icon "󰌌" "keyboard.fill" "primary";
    voice = icon "󰍬" "mic.fill" "secondary";
    schedule = icon "󰔟" "clock.fill" "primary";
    distill = icon "󰧑" "brain" "primary";
    failed = icon "󰅚" "xmark" "red";
    ask = icon "󰚩" "sparkles" "primary";
    working = icon "󰇘" "ellipsis" "secondary";
    question = icon "󰋖" "questionmark" "primary";
    conversation = icon "󰍡" "bubble.left.fill" "primary";
    claude = icon "" "asterisk" "orange";
    antigravity = icon "󱜙" "atom" "blue";
    # What can be done with an entry
    window = icon "󰕮" "macwindow" "primary";
    compose = icon "󰏫" "square.and.pencil" "primary";
    reply = icon "󰑚" "arrowshape.turn.up.left.fill" "green";
    steer = icon "󱓞" "arrow.triangle.turn.up.right.diamond.fill" "orange";
    stop = icon "󰜺" "xmark.circle.fill" "red";
    copy = icon "󰆏" "doc.on.doc.fill" "gray";
    copy-id = icon "󰌷" "number" "gray";
    open = icon "󰏌" "arrow.up.forward.square" "blue";
    branch = icon "󰘬" "arrow.triangle.branch" "gray";
    diagnose = icon "󰓙" "stethoscope" "red";
    handback = icon "󰁍" "arrow.left" "primary";
    end = icon "󰓛" "stop.fill" "red";
    delete = icon "󰆴" "trash.fill" "red";
    # Its projects and schedules
    active = icon "󰻂" "record.circle" "green";
    planning = icon "󱎖" "circle.lefthalf.filled" "orange";
    archived = icon "󰀼" "archivebox.fill" "gray";
    note = icon "󰠮" "note.text" "yellow";
    pin = icon "󰐃" "pin.fill" "orange";
    unpin = icon "󰐄" "pin.slash.fill" "gray";
    show = icon "󰈈" "eye.fill" "gray";
    hide = icon "󰈉" "eye.slash.fill" "gray";
    run = icon "󰐊" "play.fill" "green";
    pause = icon "󰏤" "pause.fill" "orange";
    reminder = icon "󰂚" "bell.fill" "yellow";
    # Its built-in schedules, by name
    morning-digest = icon "󰖨" "sun.max.fill" "primary";
    pre-daily = icon "󰃭" "calendar" "primary";
    pre-meeting = icon "󰃰" "calendar.badge.clock" "primary";
    evening-wrapup = icon "󰖚" "sunset.fill" "primary";
    tornqvist-monthly = icon "󰅶" "cup.and.saucer.fill" "primary";
    weekly-distill = icon "󰧑" "brain" "primary";

    # Lights
    light-on = icon "󰌵" "lightbulb.fill" "yellow";
    light-off = icon "󰌶" "lightbulb.slash.fill" "gray";
    brighter = icon "󰃠" "sun.max.fill" "orange";
    darker = icon "󰃞" "sun.min.fill" "orange";
    all-day = icon "󰖨" "clock.arrow.circlepath" "teal";
    scene = icon "󰏘" "paintpalette.fill" "purple";

    # Power
    shutdown = icon "󰐥" "power" "red";
    reboot = icon "󰜉" "arrow.clockwise" "orange";
    suspend = icon "󰒲" "moon.fill" "indigo";
    hibernate = icon "󰋊" "moon.zzz.fill" "purple";
    lockscreen = icon "󰌾" "lock.fill" "blue";
    screensaver = icon "󰍹" "display" "teal";
    bios = icon "󰍛" "cpu.fill" "graphite";
    windows = icon "󰖳" "square.grid.2x2.fill" "blue";
    hyprland = icon "󰍃" "rectangle.portrait.and.arrow.right" "graphite";
    cancel = icon "󰅖" "xmark" "gray";

    # reMarkable
    web = icon "󰖟" "globe" "blue";
    link = icon "󰌷" "link" "blue";
    upload = icon "󰕒" "arrow.up.doc.fill" "green";
    download = icon "󰇚" "square.and.arrow.down.fill" "green";
    annotated = icon "󰏪" "pencil.and.outline" "orange";
    screen-share = icon "󰍹" "rectangle.on.rectangle" "purple";
    screen-share-stop = icon "󰍺" "rectangle.on.rectangle.slash" "red";
    folder = icon "󰉋" "folder.fill" "cyan";
    folder-new = icon "󰝰" "folder.fill.badge.plus" "cyan";
    document = icon "󰈙" "doc.text.fill" "gray";
    key = icon "󰌋" "key.fill" "graphite";

    # Power mode
    performance = icon "󰓅" "gauge.with.dots.needle.100percent" "orange";
    balanced = icon "󰾅" "gauge.with.dots.needle.50percent" "blue";
    power-saver = icon "󰾆" "gauge.with.dots.needle.0percent" "green";
    very-light = icon "󰌪" "leaf.fill" "green";

    # Night light
    dusk = icon "󰖚" "sunset.fill" "orange";
    evening = icon "󰖔" "moon.stars.fill" "indigo";
    night = icon "󰽥" "moon.fill" "indigo";
    candle = icon "󰈸" "flame.fill" "red";
    dim = icon "󰃟" "circle.lefthalf.filled" "gray";

    # Bluetooth
    bluetooth = icon "󰂯" "dot.radiowaves.left.and.right" "blue";
    connect = icon "󰂱" "link" "blue";
    disconnect = icon "󰂲" "personalhotspot.slash" "gray";
    trusted = icon "󰦝" "checkmark.shield.fill" "green";
    headphones = icon "󰋋" "headphones" "blue";
    speaker = icon "󰓃" "hifispeaker.fill" "blue";
    keyboard = icon "󰌌" "keyboard.fill" "gray";
    mouse = icon "󰍽" "computermouse.fill" "gray";
    phone = icon "󰄜" "iphone" "gray";
    laptop = icon "󰌢" "laptopcomputer" "gray";
    gamepad = icon "󰊴" "gamecontroller.fill" "gray";
    switch-on = icon "󰔡" "switch.2" "green";
    switch-off = icon "󰨙" "switch.2" "gray";

    # Galaxy Buds
    noise-control = icon "󰂰" "waveform" "blue";
    volume = icon "󰕾" "speaker.wave.2.fill" "blue";
    equalizer = icon "󰺢" "slider.vertical.3" "blue";
    touch = icon "󰌾" "hand.tap.fill" "gray";
    find = icon "󰍉" "magnifyingglass" "blue";
    battery = icon "󰁹" "battery.100percent" "green";
    play-pause = icon "󰐎" "playpause.fill" "gray";
    start = icon "󰐊" "play.fill" "green";
    chosen = icon "󰄳" "checkmark.circle.fill" "green";
    choice = icon "󰄰" "circle" "gray";

    # Wi-Fi, by strength of the signal
    wifi-0 = icon "󰤯" "wifi" "gray";
    wifi-1 = icon "󰤟" "wifi" "gray";
    wifi-2 = icon "󰤢" "wifi" "blue";
    wifi-3 = icon "󰤥" "wifi" "blue";
    wifi-4 = icon "󰤨" "wifi" "blue";
    wifi-off = icon "󰤮" "wifi.slash" "gray";

    # AirDrop
    apple = icon "󰀵" "applelogo" "gray";
    receive-stop = icon "󰓛" "stop.fill" "red";
    checked = icon "󰄬" "checkmark" "green";
    unchecked = icon "󰄱" "square" "gray";

    # Translate and GitLab
    translate = icon "󰗊" "translate" "primary";
    polish = icon "󰏫" "wand.and.stars" "primary";
    exit = icon "󰈆" "rectangle.portrait.and.arrow.right" "primary";
    assigned = icon "" "arrow.triangle.pull" "orange";
    review = icon "" "eye.fill" "purple";

    # An answer
    type = icon "󰌌" "keyboard.fill" "primary";
    continue = icon "󰁔" "arrow.right" "primary";
    check = icon "󰄬" "checkmark" "green";

    refresh = icon "󰑐" "arrow.clockwise" "gray";
    settings = icon "󰒓" "gearshape.fill" "gray";
    back = icon "󰌍" "chevron.backward" "gray";
  };

  /*
  Bash functions that print the rows of a menu, for rofi and for DarwinShims:

  - rofi_row ICON TEXT [HINT [OPTION VALUE]…], where ICON is a name of
    rofiIcons and OPTION one of rofi, such as info. `active true` and
    `urgent true` choose other colors in rofi

  All of it is plain text. HINT is quiet, and on the right or below TEXT,
  depending on the view (rofi/views.nix). The search does not find it: a menu
  that takes a number would else choose the row that shows this number. Add it to
  meta where it should be found. rofi returns TEXT for a chosen row, so tell rows
  apart by info, or by index with `-format i`, if TEXT can contain anything.
  */
  rofiRows =
    # bash
    ''
      declare -A rofi_icons=(${lib.concatStrings (lib.mapAttrsToList (name: i: " [${name}]=${lib.escapeShellArg (
          if isDarwin
          then "${i.symbol} ${i.color}"
          else i.glyph
        )}")
        rofiIcons)})
    ''
    + (
      if isDarwin
      then ''
        rofi_theme_colors() {
          local palette=""
          export ROFI_PRIMARY=blue ROFI_SECONDARY=orange
          [ ! -r "$HOME/.theme/palette.json" ] || palette=$(<"$HOME/.theme/palette.json")
          if [[ "$palette" =~ \"primary_hex\":[[:space:]]*\"(#[0-9a-fA-F]{6})\" ]]; then
            ROFI_PRIMARY="''${BASH_REMATCH[1]}"
          fi
          if [[ "$palette" =~ \"secondary_hex\":[[:space:]]*\"(#[0-9a-fA-F]{6})\" ]]; then
            ROFI_SECONDARY="''${BASH_REMATCH[1]}"
          fi
        }
        rofi_theme_colors

        rofi_row() {
          local icon="''${rofi_icons[$1]}" text="$2" hint="''${3-}"
          shift "$(($# < 3 ? $# : 3))"
          local color="''${icon#* }"
          case "$color" in
            primary) color="$ROFI_PRIMARY" ;;
            secondary) color="$ROFI_SECONDARY" ;;
          esac
          printf '%s\000icon\037%s\037color\037%s' "$text" "''${icon%% *}" "$color"
          [ -z "$hint" ] || printf '\037hint\037%s' "$hint"
          [ $# -eq 0 ] || printf '\037%s' "$@"
          printf '\n'
        }
      ''
      else ''
        rofi_row() {
          local icon="''${rofi_icons[$1]}" text="$2" hint="''${3-}"
          shift "$(($# < 3 ? $# : 3))"
          printf '%s\000glyph\037%s' "$text" "$icon"
          [ -z "$hint" ] || printf '\037hint\037%s' "$hint"
          [ $# -eq 0 ] || printf '\037%s' "$@"
          printf '\n'
        }
      ''
    );

  /*
  rofi_row for jq, in a script that has rofiRows as well:
  rofi_row(ICON; TEXT; HINT; META; INFO) is the line of one row. HINT and META
  may be empty.
  */
  rofiRowJq =
    # jq
    ''
      def rofi_row($icon; $text; $hint; $meta; $info):
        ${builtins.toJSON rofiIcons}[$icon] as $i
        | "\u001f" as $sep
        | def option($name; $value): if $value == "" then "" else $sep + $name + $sep + $value end;
    ''
    + (
      if isDarwin
      then ''
        ({primary: $ENV.ROFI_PRIMARY, secondary: $ENV.ROFI_SECONDARY}[$i.color] // $i.color) as $color
        | $text + "\u0000icon" + $sep + $i.symbol + option("color"; $color)
          + option("hint"; $hint) + option("meta"; $meta) + option("info"; $info);
      ''
      else ''
        $text + "\u0000glyph" + $sep + $i.glyph
          + option("hint"; $hint) + option("meta"; $meta) + option("info"; $info);
        def dots: map(select(. != null and . != "")) | join(" · ");
        # Behind a row: "active", "urgent" or ""
        def rofi_state($state): if $state == "" then . else . + "\u001f" + $state + "\u001ftrue" end;
      ''
    );

  /*
  For rofi script modes on Linux that take a question, next to rofiRows (views
  with `question` and `reading` of rofi/styles.nix):

  - rofi_reading CAPTION DETAIL TEXT fills the text above the rows. Short texts
    are large, long ones end after six lines
  - rofi_hint TEXT is the quiet line in a search field whose `second` is `message`
  - rofi_action ICON TEXT HINT INFO [OPTION VALUE]… is a row that typing does not
    find, so Enter always sends what was typed
  */
  rofiQuestion =
    # bash
    ''
      pango() {
        local text="$1"
        text="''${text//&/"&amp;"}"
        text="''${text//</"&lt;"}"
        printf '%s' "''${text//$'\n'/"&#10;"}"
      }

      rofi_reading() {
        local caption="$1" detail="$2" text="$3" font line shown="" left=6 need
        text="''${text//$'\r'/}"
        if [ "''${#text}" -le 14 ] && [[ "$text" != *$'\n'* ]]; then
          font="Bold 63"
          shown="$text"
        elif [ "''${#text}" -le 64 ] && [[ "$text" != *$'\n'*$'\n'* ]]; then
          font="Bold 33"
          shown="$text"
        else
          font="Medium 18"
          while IFS= read -r line; do
            # About 58 characters fit
            need=$(((''${#line} + 57) / 58))
            need=$((need < 1 ? 1 : need))
            if [ "$need" -gt "$left" ]; then
              [ "$left" -eq 0 ] || shown+=$'\n'"''${line:0:left * 58 - 4}"
              shown+="…"
              break
            fi
            shown+=$'\n'"$line"
            left=$((left - need))
          done <<<"$text"
          shown="''${shown#$'\n'}"
        fi
        printf "\000message\037<span font='SFProDisplay Nerd Font Medium 13.5'><b>%s</b><span alpha='75%%'>%s</span></span>&#10;<span size='4pt'> </span>&#10;<span font='SFProDisplay Nerd Font %s'>%s</span>\n" \
          "$(pango "$caption")" "$(pango "''${detail:+ · $detail}")" "$font" "$(pango "$shown")"
      }

      rofi_hint() {
        printf "\000message\037<span alpha='75%%'>%s</span>\n" "$(pango "$1")"
      }

      # An invisible character that nobody types is what rofi searches
      rofi_action() {
        local icon="$1" text="$2" hint="$3" info="$4"
        shift 4
        rofi_row "$icon" $'\u2063' "$hint" info "$info" display "$text" "$@"
      }
    '';

  /*
  For rofi script modes on Linux that need a while:

  - job_start INPUT COMMAND… runs it in the background. Its files are in the
    directory $job: `input`, and `done` once it is. After this the script shows a
    view with `poll true`, which calls it with ROFI_RETV=28 and the ROFI_DATA
    `waits:$job` until there is another view. This way because rofi waits for its
    script, and meanwhile neither draws nor reacts to Esc
  - job_window tells whether the window of the job still waits for it

  The script sets job_root, a directory only for this.
  */
  rofiJobs =
    # bash
    ''
      job_start() {
        ${pkgs.coreutils}/bin/mkdir -p "$job_root"
        ${pkgs.coreutils}/bin/chmod 700 "$job_root"
        job=$(${pkgs.coreutils}/bin/mktemp -d "$job_root/job.XXXXXX")
        printf '%s' "$1" >"$job/input"
        shift
        printf '%s' "$ROFI_OUTSIDE" >"$job/rofi"
        # The one before is not waited for anymore
        printf '%s' "$job" >"$job_root/current"
        ("$@" || true; : >"$job/done") </dev/null >/dev/null 2>&1 &
        printf '\000no-custom\037false\n'
        printf '\000use-hot-keys\037true\n'
      }

      job_window() {
        [ "$(<"$job_root/current")" = "$job" ] && kill -0 "$(<"$job/rofi")" 2>/dev/null
      }

      # The rows of a view that only shows a text. Without one, rofi would close.
      # What is typed in the meantime stays. rofi looks at the reply before the
      # current one for that, so a job that was started while waiting for another
      # has to clear its text with the first poll.
      job_waits() {
        local keep=true
        if [ "$ROFI_RETV" != 28 ] && [[ "''${ROFI_DATA:-}" == waits:* ]]; then
          keep=false
        fi
        printf '\000data\037waits:%s\n' "$job"
        printf '\000keep-filter\037%s\n' "$keep"
        printf ' \000nonselectable\037true\n'
      }
    '';

  /*
  Canonical branding & UI copy for Hey Computer across NixConfig scripts and
  modules. Mirrors `hey-computer/assets/copy.json` (kept in-tree rather than
  read from `inputs.hey-computer` so flake evaluation stays independent while
  `flake.lock` lags behind unpushed hey-computer commits).
  */
  # On macOS the app's own prompt takes the place of rofi-ask: --ask, with --attach,
  # --reply-to, --steer, --placeholder, --default and --hint. It copies what is attached
  heyComputerViewer = let
    package = config.home-manager.users.${systemArgs.username}.programs.hey-computer.viewer.package or null;
  in
    if package != null
    then lib.getExe package
    else "hey-computer-viewer";

  heyComputerCopy = {
    app = "Hey Computer";
    ai = "Computer";
    ask = "Ask Computer";
    askPlaceholder = "Ask Computer…";
    conversations = "Conversations";
    projects = "Projects";
    schedules = "Schedules";
    coding = "Coding";
    codingSessions = "Coding Sessions";
    conversationsTitle = "Hey Computer Conversations";
    projectsTitle = "Hey Computer Projects";
    schedulesTitle = "Hey Computer Schedules";
    codingTitle = "Hey Computer Coding";
    toggleApp = "Toggle Hey Computer";
    openInApp = "Open in Hey Computer";
    openLiveInApp = "Open Live in Hey Computer";
    openAllSchedulesInApp = "Open All Schedules in Hey Computer";
    searchConversationsPlaceholder = "Search conversations…";
    searchProjectsPlaceholder = "Search projects…";
    searchSchedulesPlaceholder = "Search schedules…";
    searchCodingPlaceholder = "Search coding sessions…";
    needsInput = "Needs your input";
    needsInputBadge = "needs input";
    pause = "Pause";
    paused = "Paused";
    resume = "Resume";
    resumed = "Resumed";
    delete = "Delete";
    deleted = "Deleted";
    thinkingDeep = "Pondering hard…";
    thinkingCarbon = "Diving deep into this rabbit hole…";
    takeover = "Takeover from Computer";
    handback = "Handback to Computer";
  };

  /*
  What the hey-computer rofi menus share: rofiPlaceholder, plus wake_watcher,
  notify_low SUMMARY BODY (a low-urgency toast through `notify`, replacing the
  menu's previous one) and write_state JSON (atomically, to the script's
  $state_file).
  */
  heyComputerMenu = {
    notify,
    tag,
    timeout ? 2500,
  }:
    rofiPlaceholder
    # bash
    + ''

      wake_watcher() {
        ${wakeHeyComputerWatcher}
      }

      notify_low() {
        local summary="$1"
        local body="$2"
        local icon="''${3:-nix-mascot-thinking}"
        ${notify} -u low -e -t ${toString timeout} -n "$icon" -h string:synchronous:${tag} "$summary" "$body" || true
      }

      write_state() {
        local payload="$1"
        local tmp
        tmp=$(${pkgs.coreutils}/bin/mktemp "''${state_file}.XXXXXX")
        ${pkgs.coreutils}/bin/chmod 600 "$tmp"
        printf '%s\n' "$payload" >"$tmp"
        ${pkgs.coreutils}/bin/mv -f "$tmp" "$state_file"
      }
    ''
    + lib.optionalString (!isDarwin) ''

      # rofi_menu DATA KEEP, before the rows of a menu. KEEP is whether the row
      # stays selected. rofi takes that from the menu before this one, so they all
      # ask for it, and choose the first row themselves
      rofi_menu() {
        printf '\000data\037%s\n' "$1"
        printf '\000no-custom\037true\n'
        printf '\000use-hot-keys\037true\n'
        printf '\000keep-selection\037true\n'
        [ "$2" = true ] || printf '\000new-selection\0370\n'
      }

      # rofi_subject ICON STATE TITLE LABEL [DETAIL]: what a submenu is about, for
      # views with `actions` of rofi/styles.nix. STATE is active, urgent or empty
      rofi_subject() {
        local look=""
        case "$2" in
          active) look="subject { background-color: @tertiary-container; } textbox { text-color: @on-tertiary-container; } textbox-subject { border-radius: 0px; background-color: transparent; background-image: @cookie9-tertiary; text-color: @on-tertiary; }" ;;
          urgent) look="subject { background-color: @primary-container; } textbox { text-color: @on-primary-container; } textbox-subject { border-radius: 36px 36px 36px 8px; background-color: @primary; text-color: @on-primary; }" ;;
        esac
        printf '\000theme\037%s textbox-subject { content: "%s"; }\n' "$look" "''${rofi_icons[$1]}"
        printf "\000message\037<span font='SFProDisplay Nerd Font Bold 21'>%s</span>&#10;<span font='SFProDisplay Nerd Font Medium 12.75'><b>%s</b><span alpha='75%%'>%s</span></span>\n" \
          "$(pango_escape "$3")" "$(pango_escape "$4")" "$(pango_escape "''${5:+ · $5}")"
      }

      # Opens another rofi once this one is gone, as there can only be one
      after_rofi() {
        (
          while kill -0 "$ROFI_OUTSIDE" 2>/dev/null; do
            ${pkgs.coreutils}/bin/sleep 0.02
          done
          unset ROFI_OUTSIDE ROFI_RETV ROFI_INFO ROFI_DATA
          exec "$@"
        ) </dev/null >/dev/null 2>&1 &
      }
    '';

  /*
  jq definitions for the hey-computer menus, to put at the start of a jq
  program. Contains no single quotes, so it fits inside '…'.
  */
  heyComputerJq =
    # jq
    ''
      def clean($s): ($s // "" | gsub("[[:cntrl:]]+"; " ") | sub("^ +"; "") | sub(" +$"; ""));
      def trunc($s; $n): clean($s) as $t | if ($t | length) > $n then ($t[0:$n] + "…") else $t end;
      def fmt_rel($ts_ms; $now_ms):
        (($now_ms - $ts_ms) / 1000 | floor) as $d |
        if $ts_ms <= 0 then ""
        elif $d < 60 then "just now"
        elif $d < 3600 then "\($d / 60 | floor)m ago"
        elif $d < 86400 then "\($d / 3600 | floor)h ago"
        elif $d < 172800 then "yesterday"
        elif $d < 604800 then "\($d / 86400 | floor)d ago"
        else (($ts_ms / 1000) | floor | strflocaltime("%b %d"))
        end;
    '';

  # The schedules that this configuration gives to hey-computer. The icon has the same name
  builtinSchedules = [
    {
      name = "morning-digest";
      title = "Morning Brief";
    }
    {
      name = "pre-daily";
      title = "Pre-Daily Brief";
    }
    {
      name = "pre-meeting";
      title = "Pre-Meeting Dossier";
    }
    {
      name = "evening-wrapup";
      title = "Evening Wrap-Up";
    }
    {
      name = "tornqvist-monthly";
      title = "Törnqvist Coffee";
    }
    {
      name = "weekly-distill";
      title = "Weekly Distill";
    }
  ];

  # jq definitions for the schedules hey-computer runs, same rules as heyComputerJq
  heyComputerScheduleJq =
    # jq
    ''
      def title_case($s):
        ($s | gsub("[-_]+"; " ") | split(" ")
         | map(if length > 0 then (.[0:1] | ascii_upcase) + .[1:] else "" end)
         | join(" "));
      # Built-in schedules by name: their display title and icon, or null
      def builtin_schedule_title($name):
        {
          ${lib.concatMapStringsSep ",\n    " (s: ''"${s.name}": "${s.title}"'') builtinSchedules}
        }[$name];
      def schedule_icon($name):
        {
          ${lib.concatMapStringsSep ",\n    " (s: ''"${s.name}": "${rofiIcons.${s.name}.glyph}"'') builtinSchedules}
        }[$name];
      # Title of the schedule `.`, given its own title as $title: a managed
      # schedule prefers the built-in title, an agent-created one its own
      def schedule_title($title):
        (.name // "") as $name
        | builtin_schedule_title($name) as $builtin
        | if (.managed // false) == true then
            ($builtin // (if (.title // "") != "" then $title else title_case($name) end))
          elif (.title // "") != "" then $title
          else ($builtin // title_case($name))
          end;
    '';

  /*
  Defines the Hue bridge helpers of openhue's config: find_config,
  read_cfg_key FILE KEY, and, once the script has set $bridge and $api_key,
  bridge_get PATH [CURL_ARGS…] and bridge_put PATH JSON (status 1 on any
  error). The key reaches curl through a file descriptor, never its argv,
  where `ps` would show it. -k because the bridge's certificate is self-signed.
  */
  hueBridge = {maxTime}:
  # bash
  ''
    # Match openhue/config.go resolution ($XDG_CONFIG_HOME/openhue/config.yaml or ~/.openhue/config.yaml)
    find_config() {
      if [ -n "''${XDG_CONFIG_HOME:-}" ] && [ -f "''${XDG_CONFIG_HOME}/openhue/config.yaml" ]; then
        printf '%s' "''${XDG_CONFIG_HOME}/openhue/config.yaml"
      elif [ -f "''${HOME}/.openhue/config.yaml" ]; then
        printf '%s' "''${HOME}/.openhue/config.yaml"
      elif [ -f "''${HOME}/.config/openhue/config.yaml" ]; then
        printf '%s' "''${HOME}/.config/openhue/config.yaml"
      fi
    }

    read_cfg_key() {
      local file="$1"
      local key="$2"
      ${pkgs.gawk}/bin/awk -F: -v k="$key" '
        tolower($1) ~ "^[[:space:]]*" k "[[:space:]]*$" {
          sub(/^[^:]*:[[:space:]]*/, "")
          gsub(/^["\047]|["\047][[:space:]]*$/, "")
          gsub(/[[:space:]]+$/, "")
          print
          exit
        }
      ' "$file"
    }

    # printf is a builtin, so the key is in no process's argv
    hue_key_header() {
      printf 'hue-application-key: %s\n' "$api_key"
    }

    bridge_get() {
      local path="$1"
      shift
      ${pkgs.curl}/bin/curl -sk --max-time ${toString maxTime} "$@" \
        -H @<(hue_key_header) \
        "https://''${bridge}/clip/v2/resource/''${path}" 2>/dev/null
    }

    bridge_put() {
      local path="$1"
      local body="$2"
      [ -n "$bridge" ] && [ -n "$api_key" ] || return 1

      local resp http_code json_body
      resp=$(${pkgs.curl}/bin/curl -sk --max-time ${toString maxTime} -w '\n%{http_code}' \
        -X PUT \
        -H @<(hue_key_header) \
        -H "Content-Type: application/json" \
        -d "$body" \
        "https://''${bridge}/clip/v2/resource/''${path}" 2>/dev/null) || return 1

      http_code=$(printf '%s\n' "$resp" | ${pkgs.coreutils}/bin/tail -n 1)
      json_body=$(printf '%s\n' "$resp" | ${pkgs.gnused}/bin/sed '$d')

      case "$http_code" in
        2??)
          if [ -n "$json_body" ] && printf '%s' "$json_body" | ${pkgs.jq}/bin/jq -e '(.errors // []) | length > 0' >/dev/null 2>&1; then
            return 1
          fi
          return 0
          ;;
        *)
          return 1
          ;;
      esac
    }
  '';

  /*
  Defines capture_region FILE: freezes the screen, lets the user select a
  region with slurp and saves it to FILE with grim, synchronously (hyprshot
  backgrounds grim and exits as soon as slurp closes, racing against 5K PNG
  writes). Returns 1 if the selection was cancelled and 2 if grim failed. The
  script should `trap cleanup_freeze EXIT`, so no frozen screen outlives it.
  */
  captureRegion =
    # bash
    ''
      FREEZE_PID=""
      cleanup_freeze() {
        if [ -n "$FREEZE_PID" ]; then
          kill "$FREEZE_PID" 2>/dev/null || true
          wait "$FREEZE_PID" 2>/dev/null || true
          FREEZE_PID=""
        fi
      }

      capture_region() {
        local geom
        ${pkgs.hyprpicker}/bin/hyprpicker -r -z -q >/dev/null 2>&1 &
        FREEZE_PID=$!
        ${pkgs.coreutils}/bin/sleep 0.15

        if ! geom="$(${pkgs.slurp}/bin/slurp -d 2>/dev/null)" || [ -z "$geom" ]; then
          cleanup_freeze
          return 1
        fi
        if ! ${pkgs.grim}/bin/grim -g "$geom" "$1"; then
          cleanup_freeze
          return 2
        fi
        cleanup_freeze
      }
    '';

  # Resolves a Hyprland/DRM connector name (e.g. DP-1) to its writable /dev/i2c-<N>
  # bus number. Checks sysfs first (fast path on AMD/Intel), then falls back to a
  # cached `ddcutil detect --terse` lookup for drivers like nvidia-drm that do not
  # expose /sys/class/drm/card*-<connector>/{i2c-*,ddc} symlinks.
  ddcI2cBus =
    # bash
    ''
      invalidate_i2c_bus() {
        local connector="$1"
        ${pkgs.coreutils}/bin/rm -f "''${XDG_RUNTIME_DIR:-/tmp}/ddc-i2c-bus-''${connector}"
      }

      find_i2c_bus() {
        local connector="$1"
        local candidate i2c_dev candidate_bus bus_cache line cur_bus=""
        # DisplayPort exposes its AUX DDC/CI bus directly under card*-DP-*/i2c-*;
        # HDMI/DVI fall back to the card*-*/ddc symlink.
        for candidate in /sys/class/drm/card*-"''${connector}"/i2c-* /sys/class/drm/card*-"''${connector}"/ddc; do
          [ -e "$candidate" ] || continue
          i2c_dev=$(${pkgs.coreutils}/bin/basename "$(${pkgs.coreutils}/bin/readlink -f "$candidate")")
          candidate_bus="''${i2c_dev#i2c-}"
          if [[ "$candidate_bus" =~ ^[0-9]+$ ]] && [ -w "/dev/i2c-$candidate_bus" ]; then
            printf '%s\n' "$candidate_bus"
            return 0
          fi
        done

        # nvidia-drm does not expose i2c-*/ddc symlinks under /sys/class/drm/card*-<connector>,
        # so fall back to `ddcutil detect --terse` and cache the resolved bus in XDG_RUNTIME_DIR.
        bus_cache="''${XDG_RUNTIME_DIR:-/tmp}/ddc-i2c-bus-''${connector}"
        if [ -r "$bus_cache" ]; then
          read -r candidate_bus < "$bus_cache" 2>/dev/null || candidate_bus=""
          if [[ "$candidate_bus" =~ ^[0-9]+$ ]] && [ -w "/dev/i2c-$candidate_bus" ]; then
            printf '%s\n' "$candidate_bus"
            return 0
          fi
        fi

        while IFS= read -r line; do
          line="''${line%"''${line##*[![:space:]]}"}"
          case "$line" in
            Display\ *)
              cur_bus=""
              ;;
            *"I2C bus:"*"/dev/i2c-"*)
              cur_bus="''${line##*/dev/i2c-}"
              cur_bus="''${cur_bus%%[^0-9]*}"
              ;;
            *"DRM connector:"*"-''${connector}")
              if [[ "$cur_bus" =~ ^[0-9]+$ ]] && [ -w "/dev/i2c-$cur_bus" ]; then
                printf '%s\n' "$cur_bus" > "$bus_cache" 2>/dev/null || true
                printf '%s\n' "$cur_bus"
                return 0
              fi
              ;;
          esac
        done < <(${pkgs.ddcutil}/bin/ddcutil detect --terse 2>/dev/null || true)

        return 1
      }
    '';

  # Synchronous brightness OSD notification (shared by brightness-change-notify
  # on laptops and adjust-brightness on desktops without /sys/class/backlight).
  # Takes scripts.nixos-notify, as helpers have no access to scripts.
  notifyBrightness = nixos-notify:
  # bash
  ''
    notify_brightness() {
      local percent="$1"
      local nerd_icon
      if [ "$percent" -eq 0 ]; then
        nerd_icon="󰃚"
      elif [ "$percent" -le 15 ]; then
        nerd_icon="󰃛"
      elif [ "$percent" -le 30 ]; then
        nerd_icon="󰃜"
      elif [ "$percent" -le 50 ]; then
        nerd_icon="󰃝"
      elif [ "$percent" -le 70 ]; then
        nerd_icon="󰃞"
      elif [ "$percent" -le 90 ]; then
        nerd_icon="󰃟"
      else
        nerd_icon="󰃠"
      fi
      ${nixos-notify} -e \
        -u low \
        -n "nix-mascot-with-lantern" \
        -h "int:value:$percent" \
        -h string:synchronous:brightness-change-notify \
        -t 1600 \
        "Backlight $nerd_icon" "''${percent}%" || true
    }
  '';

  /*
  Defines solar_target, the night light curve shared by nightlight (Linux,
  hyprsunset) and night-shift-sync (macOS, Night Shift), read from the
  services.configured.hyprsunset options so both follow the same ramp.
  Prints "<temp_kelvin> <gamma_pct> <elevation_deg> <phase>".
  */
  solarTarget = let
    cfg = hmCfg.services.configured.hyprsunset;
  in
    # bash
    ''
      solar_target() {
        ${pkgs.python3}/bin/python3 - "${toString cfg.latitude}" "${toString cfg.longitude}" "${toString cfg.dayTemperature}" "${toString cfg.nightTemperature}" "${toString cfg.minElevation}" "${toString cfg.maxElevation}" "${toString cfg.nightGamma}" <<'PY'
      import datetime, math, sys

      lat = float(sys.argv[1])
      lng = float(sys.argv[2])
      day_temp = int(sys.argv[3])
      night_temp = int(sys.argv[4])
      min_elev = float(sys.argv[5])
      max_elev = float(sys.argv[6])
      night_gamma = int(sys.argv[7])

      now = datetime.datetime.now(datetime.timezone.utc)
      # Julian day since J2000.0 (NOAA solar position approximation, <0.5 deg error)
      doy = now.timetuple().tm_yday
      frac_hour = now.hour + now.minute / 60.0 + now.second / 3600.0
      gamma_yr = 2.0 * math.pi / 365.0 * (doy - 1 + (frac_hour - 12.0) / 24.0)

      eqtime = 229.18 * (
          0.000075
          + 0.001868 * math.cos(gamma_yr)
          - 0.032077 * math.sin(gamma_yr)
          - 0.014615 * math.cos(2 * gamma_yr)
          - 0.040849 * math.sin(2 * gamma_yr)
      )
      decl = (
          0.006918
          - 0.399912 * math.cos(gamma_yr)
          + 0.070257 * math.sin(gamma_yr)
          - 0.006758 * math.cos(2 * gamma_yr)
          + 0.000907 * math.sin(2 * gamma_yr)
          - 0.002697 * math.cos(3 * gamma_yr)
          + 0.00148 * math.sin(3 * gamma_yr)
      )

      tst = (frac_hour * 60.0 + eqtime + 4.0 * lng) % 1440.0
      ha_deg = tst / 4.0 - 180.0
      ha = math.radians(ha_deg)
      lat_r = math.radians(lat)

      sin_elev = math.sin(lat_r) * math.sin(decl) + math.cos(lat_r) * math.cos(decl) * math.cos(ha)
      elev = math.degrees(math.asin(max(-1.0, min(1.0, sin_elev))))

      if elev >= max_elev:
          t = 0.0
          phase = "Day"
      elif elev <= min_elev:
          t = 1.0
          phase = "Night"
      else:
          linear = (max_elev - elev) / (max_elev - min_elev)
          # Raised-cosine ease for a smooth twilight ramp
          t = 0.5 * (1.0 - math.cos(math.pi * linear))
          phase = "Twilight"

      raw_temp = day_temp - t * (day_temp - night_temp)
      temp = int(round(raw_temp / 50.0) * 50)
      temp = max(2000, min(day_temp, temp))

      raw_gamma = 100.0 - t * (100.0 - night_gamma)
      gamma_pct = int(round(raw_gamma))
      gamma_pct = max(50, min(100, gamma_pct))

      print(f"{temp} {gamma_pct} {elev:.1f} {phase}")
      PY
      }
    '';

  hmCfg =
    if systemArgs != null
    then config.home-manager.users.${systemArgs.username} or {}
    else {};
  lgModes = hmCfg.programs.configured.hyprland.lgUltragear.modes or {};
  lgUltragear = import ./lgUltragear.nix ({inherit lib;} // lib.optionalAttrs (lgModes != {}) {modes = lgModes;});

  # Shared M3 Expressive SVG geometry library
  materialShapesDir = "${pkgs.writers.writePython3Bin "material_shapes.py" {} (builtins.readFile ./material_shapes.py)}/bin";
  # Images of the module, drawn by its shapes.py
  shapesOf = module: extraArgs:
    pkgs.runCommand "${module}-shapes" {
      PYTHONPATH = materialShapesDir;
    } ''
      ${pkgs.writers.writePython3 "${module}-shapes.py" {} (builtins.readFile (./modules + "/${module}/shapes.py"))} "$out" ${extraArgs}
    '';
  waybarShapes = shapesOf "waybar" "";
  swayncShapes = shapesOf "swaync" "";
  hyprlockShapes = shapesOf "hyprlock" (lib.escapeShellArg (
    if systemArgs != null
    then systemArgs.username
    else "mn"
  ));
  # Themes of the rofi views on Linux, see there
  rofi = import ./rofi/views.nix {inherit pkgs lib;};
in {
  inherit mkScript mkLegacyScript playSound clipboard openUrl;
  inherit solarTarget hyprEnv hyprLiveInstance waybarSignal menubarSignal wakeHeyComputerWatcher keyringState timeGreeting;
  inherit materialShapesDir waybarShapes swayncShapes hyprlockShapes;
  inherit (rofi) rofiViews rofiView rofiViewArgs rofiShapes;
  # DarwinShims has one look for all menus and would show this as a row
  rofiLayout =
    if isDarwin
    then _: ""
    else rofi.rofiLayout;
  inherit rofiPlaceholder rofiIcons rofiRows rofiRowJq rofiQuestion rofiJobs heyComputerViewer heyComputerCopy heyComputerMenu heyComputerJq heyComputerScheduleJq builtinSchedules hueBridge captureRegion ddcI2cBus notifyBrightness lgUltragear;
}
