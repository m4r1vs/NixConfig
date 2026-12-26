{
  lib,
  config,
  pkgs,
  systemArgs,
  ...
}:
with lib; let
  cfg = config.services.configured.yabai;
  signing = config.configured.codeSigning;
  focusUnderCursor = pkgs.writeShellScript "focus_under_cursor" ''
    if yabai -m query --windows --space |
        ${pkgs.jq}/bin/jq -er 'map(select(."has-focus")) | length == 0' >/dev/null; then
      yabai -m window --focus mouse 2>/dev/null || true
    fi
  '';
  # Hyprland's SUPER+G ("zoomed out") per Space, sizes and defaults in
  # home-manager/zoomedOut.nix: padding shrinks a tiled Space to the rectangle
  # for its display and number of tiled windows. Spaces on a display at least
  # highResMinWidth wide, and defaultOnWorkspaces elsewhere, are zoomed out
  # unless toggled; a toggle lasts until the Space moves to another display.
  # On a floating Space, toggle puts the focused window into the rectangle.
  #   zoomed_out [toggle [space]]  flip the Space's state
  #   zoomed_out sync              re-pad every Space (window/Space signals)
  #   zoomed_out refresh           re-read the menu bar/Dock insets, then sync
  # When a zoomed-out Space reaches 2 or 3 tiled windows (or moves to another
  # display), sync also sets the tier's splits once; splits dragged by hand
  # stay until the count changes again.
  zoomedOutSizes = let
    zoomedOut = import ../../../home-manager/zoomedOut.nix;
  in
    pkgs.writeText "zoomed-out.json" (builtins.toJSON {
      inherit (zoomedOut) highResMinWidth defaultOnWorkspaces;
      sizes = zoomedOut.yabai;
    });
  zoomedOut = pkgs.writeShellScript "zoomed_out" ''
    jq=${pkgs.jq}/bin/jq
    mode=''${1:-toggle}
    dir=/tmp/yabai-zoomed-out-$(id -u)
    overrides=$dir/overrides # <space uuid> <display uuid> on|off
    applied=$dir/applied     # <space uuid> <padding> <tier@display|off> as last set by sync
    insets=$dir/insets.json
    lock=$dir/lock
    rerun=$dir/rerun
    pending=$dir/pending     # toggles to merge into overrides under the lock
    # $dir/sizes.json, if present, replaces the built-in sizes (for tuning)
    sizes=$dir/sizes.json
    [ -s "$sizes" ] || sizes=${zoomedOutSizes}
    mkdir -p "$dir" && touch "$overrides" "$applied" || exit 1

    # yabai pads from the visible frame (below the menu bar, beside a shown
    # Dock); AppKit knows its insets per screen, matched to yabai by x and width
    read_insets() {
      ${pkgs.darwin-shims}/bin/darwin-shims screen-insets >"$insets.tmp" 2>/dev/null && mv "$insets.tmp" "$insets"
    }

    # Prints, for every Space:
    #   O <space uuid> <display uuid> on|off   an override still valid
    #   S <space uuid> on|off <type> <x> <y> <w> <h>   state, 1-window rect (global)
    #   P <space uuid> <index> <padding>       padding wanted on a tiled Space
    # yabai at times cuts whole-list queries off after "["; then assemble the
    # list one display at a time
    query_list() {
      list=$(yabai -m query "--$1") &&
        printf '%s' "$list" | "$jq" -e 'type == "array"' >/dev/null 2>&1 &&
        { printf '%s' "$list"; return 0; }
      i=1
      while item=$(yabai -m query "--$1" --display "$i" 2>/dev/null); do
        printf '%s\n' "$item"
        i=$((i + 1))
      done | "$jq" -se 'if length > 0 and (.[0] | type == "array") then add else . end'
    }

    # The windows that share a tiled Space's area
    tiled='.subrole == "AXStandardWindow" and ."root-window" and (."is-floating" | not)
      and (."is-minimized" | not) and (."is-hidden" | not) and .scratchpad == ""'

    # The 3-window shape of a Space: <window over the full height|-> <window over
    # the full width|-> <full-height one on the left 0|1> <upper of the other
    # two|-> <other two side by side 0|1>
    shape() {
      yabai -m query --windows --space "$1" | "$jq" -r '
        def near($a; $b): ($a - $b) * ($a - $b) <= 1;
        [.[] | select('"$tiled"') | .id as $id | .frame
          | {id: $id, x: (.x | round), y: (.y | round), r: (.x + .w | round), b: (.y + .h | round)}] as $w
        | ($w | map(.x) | min) as $x0 | ($w | map(.r) | max) as $x1
        | ($w | map(.y) | min) as $y0 | ($w | map(.b) | max) as $y1
        | (first($w[] | select(near(.y; $y0) and near(.b; $y1))) // null) as $tall
        | (first($w[] | select(near(.x; $x0) and near(.r; $x1))) // null) as $wide
        | ([$w[] | select(.id != ($tall.id // -1))] | sort_by(.y, .x)) as $rest
        | "\($tall.id // "-") \($wide.id // "-") \(if $tall != null and near($tall.x; $x0) then 1 else 0 end)"
          + " \($rest[0].id // "-") \(if ($rest | length) == 2 and near($rest[0].y; $rest[1].y) then 1 else 0 end)"'
    }

    # Sets the splits of a tier: 2 windows side by side, or 3 with one over
    # the full height on the left and two stacked on the right
    apply_layout() { # <space index> <count> <split> <stack split>
      space=$1 split=$3 stack=$4
      if [ "$2" = 2 ]; then
        id=$(yabai -m query --windows --space "$space" |
          "$jq" -r "[.[] | select($tiled) | select(.\"split-child\" == \"first_child\")][0].id // empty")
        [ -z "$id" ] || yabai -m window "$id" --ratio "abs:$split"
        return
      fi
      [ "$stack" != - ] || return
      set -- $(shape "$space")
      if [ "$1" = - ]; then
        [ "$2" != - ] || return
        yabai -m window "$2" --toggle split
        set -- $(shape "$space")
        [ "$1" != - ] || return
      fi
      if [ "$3" = 0 ]; then
        yabai -m space "$space" --mirror y-axis
        set -- $(shape "$space")
      fi
      if [ "$5" = 1 ]; then
        yabai -m window "$4" --toggle split
        set -- $(shape "$space")
      fi
      yabai -m window "$1" --ratio "abs:$split"
      yabai -m window "$4" --ratio "abs:$stack"
    }

    # Also prints, per tiled Space:
    #   P <space uuid> <index> <padding> <tier@display|off> <tiled windows> <split|-> <stack split|->
    plan() {
      spaces=$(query_list spaces) &&
        displays=$(query_list displays) &&
        windows=$(yabai -m query --windows) || return 1
      if ! [ -s "$insets" ] || ! "$jq" -e --argjson d "$displays" \
        'all($d[]; .frame as $f | any(.[]; .x == ($f.x | round) and .w == ($f.w | round)))' "$insets" >/dev/null 2>&1; then
        read_insets
      fi
      "$jq" -nr \
        --argjson spaces "$spaces" --argjson displays "$displays" --argjson windows "$windows" \
        --slurpfile cfg "$sizes" --slurpfile insets "$insets" --rawfile ov "$overrides" \
        --argjson pad "[$(yabai -m config top_padding),$(yabai -m config bottom_padding),$(yabai -m config left_padding),$(yabai -m config right_padding)]" '
        def abs: if . < 0 then -. else . end;
        def rects($w; $h):
          $cfg[0].sizes["\($w)x\($h)"] // (
            [$cfg[0].sizes | to_entries[] | (.key | split("x") | map(tonumber)) as [$kw, $kh]
              | {r: .value, $kw, $kh, d: (($kw - $w | abs) + ($kh - $h | abs))}]
            | min_by(.d) as $b
            | $b.r | map(. + {x: (.x * $w / $b.kw | round), y: (.y * $h / $b.kh | round),
                              w: (.w * $w / $b.kw | round), h: (.h * $h / $b.kh | round)}));
        ($ov | split("\n") | map(select(length > 0) | split(" ")
          | {key: .[0], value: {display: .[1], on: (.[2] == "on")}}) | from_entries) as $o
        | $spaces[] | . as $s
        | ($displays[] | select(.index == $s.display)) as $d
        | ($d.frame | {x: (.x | round), y: (.y | round), w: (.w | round), h: (.h | round)}) as $f
        | ($o[$s.uuid] | if . != null and .display == $d.uuid then . else null end) as $override
        | (if $override != null then $override.on
           else $f.w >= $cfg[0].highResMinWidth or ($cfg[0].defaultOnWorkspaces | index($s.index)) != null end) as $on
        | rects($f.w; $f.h) as $rects
        | (if $override != null then "O \($s.uuid) \($d.uuid) \(if $on then "on" else "off" end)" else empty end),
          "S \($s.uuid) \(if $on then "on" else "off" end) \($s.type) \($f.x + $rects[0].x) \($f.y + $rects[0].y) \($rects[0].w) \($rects[0].h)",
          (select($s.type == "bsp" and ($s."is-native-fullscreen" | not))
            | ([$windows[] | select(.space == $s.index) | select('"$tiled"')] | length) as $count
            | ($rects[([$count, 1] | max) - 1] // $rects[-1]) as $r
            | (first($insets[0][] | select(.x == $f.x and .w == $f.w)) // {top: 0, bottom: 0, left: 0, right: 0}) as $i
            | (if $on then
                 [$r.y - $i.top, $f.h - $r.y - $r.h - $i.bottom, $r.x - $i.left, $f.w - $r.x - $r.w - $i.right]
                 | to_entries | map([.value, $pad[.key]] | max)
               else $pad end) as $p
            | "P \($s.uuid) \($s.index) abs:\($p | map(tostring) | join(":"))"
              + " \(if $on then "\([$count, ($rects | length)] | min)@\($f.w)x\($f.h)" else "off" end)"
              + " \($count) \($r.split // "-") \($r.stackSplit // "-")")'
    }

    sync_once() {
      if [ -s "$pending" ] && mv "$pending" "$pending.work"; then
        while read -r uuid display state; do
          { grep -v "^$uuid " "$overrides"; printf "%s %s %s\n" "$uuid" "$display" "$state"; } >"$overrides.tmp" &&
            mv "$overrides.tmp" "$overrides"
        done <"$pending.work"
        rm -f "$pending.work"
      fi
      out=$(plan) || return 1
      printf '%s\n' "$out" | while read -r kind uuid display state; do
        if [ "$kind" = O ]; then printf "%s %s %s\n" "$uuid" "$display" "$state"; fi
      done >"$overrides.tmp" && mv "$overrides.tmp" "$overrides"
      printf '%s\n' "$out" | while read -r kind uuid index padding layout count split stack; do
        [ "$kind" = P ] || continue
        set -- $(grep "^$uuid " "$applied")
        if [ "''${2:-}" != "$padding" ]; then
          yabai -m space "$index" --padding "$padding" || continue
        fi
        if [ "$layout" != off ] && [ "''${3:-}" != "$layout" ] && [ "$split" != - ]; then
          case $count in 2 | 3) apply_layout "$index" "$count" "$split" "$stack" >/dev/null 2>&1 ;; esac
        fi
        printf '%s %s %s\n' "$uuid" "$padding" "$layout"
      done >"$applied.tmp" && mv "$applied.tmp" "$applied"
    }

    # Signals come in bursts: one sync at a time, and one more if any
    # arrived while it ran
    run_sync() {
      while :; do
        if mkdir "$lock" 2>/dev/null; then
          trap 'rmdir "$lock" 2>/dev/null' EXIT
          rm -f "$rerun"
          sync_once
          rmdir "$lock" 2>/dev/null
          trap - EXIT
          [ -e "$rerun" ] || return 0
        elif [ $(($(date +%s) - $(/usr/bin/stat -f %m "$lock" 2>/dev/null || date +%s))) -gt 10 ]; then
          rmdir "$lock" 2>/dev/null
        else
          touch "$rerun"
          [ -d "$lock" ] && return 0
        fi
      done
    }

    case $mode in
      sync) run_sync ;;
      refresh) rm -f "$insets" && run_sync ;;
      toggle)
        space=$(yabai -m query --spaces --space ''${2:-}) || exit 1
        uuid=$(printf '%s' "$space" | "$jq" -r .uuid)
        set -- $(plan | grep "^S $uuid ")
        [ "$#" -eq 8 ] || exit 1
        state=$3 type=$4 x=$5 y=$6 w=$7 h=$8
        if [ "$type" != bsp ]; then
          yabai -m window --move "abs:$x:$y" && exec yabai -m window --resize "abs:$w:$h"
        fi
        [ "$state" = on ] && state=off || state=on
        display=$(yabai -m query --displays --space "$(printf '%s' "$space" | "$jq" -r .index)" | "$jq" -r .uuid)
        printf "%s %s %s\n" "$uuid" "$display" "$state" >>"$pending"
        run_sync
        ;;
      *) exit 2 ;;
    esac
  '';
  # The apps Hyprland keeps on a numbered workspace open on the same Space
  # here. Scratchpads are Ghostty windows too, so they are left out.
  spaceApps =
    imap1 (i: app: app // {label = "startup_space_${toString i}";})
    (filter (app: app.darwin != null && isInt app.workspace)
      config.home-manager.users.${systemArgs.username}.programs.configured.hyprland.startupApps);
  spaceRules =
    concatMapStrings (app: ''
      yabai -m rule --add label=${app.label} app=${escapeShellArg app.darwin.app} title!="^scratchpad_" space=${toString app.workspace}
    '')
    spaceApps;
  # Rules only see new windows; apps that opened at login before yabai did
  # are moved once the Spaces exist
  applySpaceRules =
    concatMapStrings (app: ''
      yabai -m rule --apply ${app.label}
    '')
    spaceApps;

  hmCfg = config.home-manager.users.${systemArgs.username};
  ghosttyApp = "${hmCfg.programs.ghostty.package}/Applications/Ghostty.app";
  hasHeyComputer = hmCfg.programs.configured.hey-computer.enable or false;

  # Ctrl does in Mac apps what it does on Linux: skhd forwards it as Command.
  # Left Command is SUPER, so this is the left hand's way to an app's own
  # shortcuts (right Command always reaches them, also in password fields, where
  # macOS hides the keys from skhd).
  # Left out on purpose: h/m/q (hide, minimize and quit on macOS), shift+s and
  # shift+g (hotkeys 31 and 260 in symbolic-hotkeys.nix), and d/e/j/y, which
  # mean something else in most Mac apps.
  ctrlAsCmd = let
    chars = stringToCharacters;
    forward = from: to: ''
      ${from} [
        @native_ctrl ~
        * | ${to}
      ]
    '';
    same = mods: map (key: forward "ctrl${mods} - ${key}" "cmd${mods} - ${key}");
  in
    concatStrings (
      same "" (chars "abcfgiklnoprstuvwxz1234567890"
        # - = \ , / and Return
        ++ ["0x1B" "0x18" "0x2A" "0x2B" "0x2C" "return"])
      ++ same " + shift" (chars "abcfklnoprtvwxz" ++ ["0x18"])
      # Moving and deleting by word
      ++ map (key: forward "ctrl - ${key}" "alt - ${key}") ["left" "right" "backspace" "delete"]
    );

  # The side browser (Linux: special workspace on F12) as a yabai scratchpad on F3
  sideBrowser = hmCfg.programs.configured.browser.resolved.side;
  sideBrowserBundle = let
    inherit (sideBrowser.darwin) bundle;
  in
    if hasPrefix "/" bundle
    then bundle
    else "${hmCfg.home.homeDirectory}/${hmCfg.targets.darwin.copyApps.directory}/${bundle}";
  sideBrowserGrid = "11:11:1:1:9:9";
  # Runs when no window holds the scratchpad: the yabai rule below only tags a
  # window the browser opens later, so adopt one that is already open, and
  # start the browser (or have it reopen a window) when there is none.
  showSideBrowser = pkgs.writeShellScript "show_side_browser" ''
    yabai=${config.services.yabai.package}/bin/yabai
    wid=$(
      "$yabai" -m query --windows |
        ${pkgs.jq}/bin/jq -r --arg app ${escapeShellArg sideBrowser.darwin.app} \
          'map(select((.app | test($app)) and .subrole == "AXStandardWindow" and (."is-minimized" | not) and (."is-hidden" | not))) | first | .id // empty'
    )
    if [ -z "$wid" ]; then
      exec open -a ${escapeShellArg sideBrowserBundle}
    fi
    "$yabai" -m window "$wid" --scratchpad ${sideBrowser.name} || exit 1
    space=$("$yabai" -m query --spaces --space | ${pkgs.jq}/bin/jq -r .index)
    "$yabai" -m window "$wid" --space "$space" 2>/dev/null || true
    "$yabai" -m window "$wid" --grid ${sideBrowserGrid}
    exec "$yabai" -m window --focus "$wid"
  '';
in {
  options.services.configured.yabai = {
    enable = mkEnableOption "Enable the Yabai tiling WM for MacOS";
  };

  config = mkIf cfg.enable {
    services = {
      yabai = {
        enable = true;
        package = pkgs.yabai;
        config = {
          focus_follows_mouse = "autofocus";
          mouse_modifier = "fn";
          layout = "bsp";
          mouse_follows_focus = "off";
          window_placement = "second_child";
          window_opacity = "on";
          active_window_opacity = 1.0;
          normal_window_opacity = 0.96;
          space_animation_duration = 0.125;
          top_padding = 4;
          bottom_padding = 6;
          left_padding = 6;
          right_padding = 6;
          window_gap = 6;
        };
        extraConfig =
          # bash
          ''
            yabai -m rule --add app="^Riot Client$" manage=off
            yabai -m rule --add app="^System Settings$" manage=off
            yabai -m rule --add app="^League of Legends$" manage=off
            yabai -m rule --add app="^Nix$" manage=off
            yabai -m rule --add app="^mpv$" manage=off

            yabai -m rule --add app="^TV$" title="^.{3,}$" manage=off # match any Apple TV Window with more than 2 letters (should apply to the popout player)
            yabai -m rule --add app="^Gemini$" title="^Gemini Mini Chat.*$" manage=off # Gemini App mini chat
            yabai -m rule --add title="^General$" manage=off # most of apple settings windows are named "General"

            yabai -m rule --add title="^scratchpad_yazi$" scratchpad=yazi grid=11:11:1:1:9:9
            yabai -m rule --add title="^scratchpad_spotify$" scratchpad=spotify grid=11:11:2:1:7:9
            ${optionalString hasHeyComputer ''yabai -m rule --add app="^Hey Computer$" subrole="^AXStandardWindow$" label=hey_computer scratchpad=hey_computer grid=11:11:1:1:9:9''}
            ${optionalString (sideBrowser != null) ''yabai -m rule --add app=${escapeShellArg sideBrowser.darwin.app} subrole="^AXStandardWindow$" label=side_browser scratchpad=${sideBrowser.name} grid=${sideBrowserGrid}''}

            ${spaceRules}
            yabai -m space 1 --label Browser
            yabai -m space 2 --label Terminal
            yabai -m space 3 --label Obsidian
            yabai -m space 4 --label "Scratch 1"
            yabai -m space 5 --label "Scratch 2"
            yabai -m space 6 --label "Scratch 3"
            yabai -m space 7 --label "Scratch 4"
            yabai -m space 8 --label "Scratch 5"
            yabai -m space 9 --label Messages

            # Try to focus the windows instead of finder ghost window:
            yabai -m signal --add event=window_destroyed action="${focusUnderCursor}"
            yabai -m signal --add event=window_minimized action="${focusUnderCursor}"
            yabai -m signal --add event=application_hidden action="${focusUnderCursor}"

            # Zoomed-out padding follows the tiled-window count and the display
            # of each Space (moves between Spaces run it from skhd below)
            for event in window_created window_destroyed window_minimized window_deminimized \
              application_hidden application_visible application_terminated \
              space_created space_destroyed mission_control_exit; do
              yabai -m signal --add event="$event" label="zoomed_out_$event" action="${zoomedOut} sync"
            done
            for event in display_added display_removed display_moved display_resized \
              menu_bar_hidden_changed dock_did_change_pref system_woke; do
              yabai -m signal --add event="$event" label="zoomed_out_$event" action="${zoomedOut} refresh"
            done

            TARGET_SPACES=9
            CURRENT_SPACES=$(yabai -m query --spaces | jq 'length')
            if [ "$CURRENT_SPACES" -lt "$TARGET_SPACES" ]; then
              SPACES_TO_CREATE=$((TARGET_SPACES - CURRENT_SPACES))
              for ((i=0; i<SPACES_TO_CREATE; i++)); do
                yabai -m space --create
              done
            fi

            ${applySpaceRules}
            # A browser or viewer window left open across a yabai restart would
            # tile as a regular window; make it a scratchpad again
            ${optionalString hasHeyComputer "yabai -m rule --apply hey_computer"}
            ${optionalString (sideBrowser != null) "yabai -m rule --apply side_browser"}
            # A restarted yabai starts with default padding everywhere
            rm -f "/tmp/yabai-zoomed-out-$(id -u)/applied"
            ${zoomedOut} refresh
            while true; do
              yabai -m config focus_follows_mouse autofocus
              sleep 60
            done
          '';
        enableScriptingAddition = true;
      };
    };

    # The daemon runs from the signed copy. The scripting addition and its
    # sudoers rule stay on the store path, which only root can write to.
    launchd.user.agents.yabai.serviceConfig.Program = mkIf signing.enable signing.programs.yabai.target;
    configured.codeSigning.programs.yabai = {
      source = "${config.services.yabai.package}/bin/yabai";
      target = "/usr/local/libexec/yabai";
      identifier = "yabai";
      agent = "org.nixos.yabai";
    };

    # skhdConfig stays empty, so skhd reads the home-manager skhdrc below.
    # Never run `skhd --install-service`/`--start-service`: they register a
    # second (SMAppService) instance and every hotkey would fire twice.
    services.skhd = {
      enable = true;
      package = pkgs.skhd-zig;
    };
    # Start the binary inside the signed bundle (not the bin/ symlink), so
    # the Accessibility grant for com.jackielii.skhd applies.
    launchd.user.agents.skhd.serviceConfig.ProgramArguments = mkForce [
      "${pkgs.skhd-zig}/Applications/skhd.app/Contents/MacOS/skhd"
    ];

    home-manager.users.${systemArgs.username}.home.file = {
      # skhd watches the file it read, but a switch only repoints the symlink
      # to a new store path, so tell the running instance to re-read it
      ".config/skhd/skhdrc".onChange = ''
        run ${pkgs.skhd-zig}/bin/skhd --reload || warnEcho "skhd did not reload its config; run skhd --reload"
      '';
      ".config/skhd/skhdrc".text = ''
        # dash skips zsh startup on every hotkey; all bindings are POSIX sh.
        .shell "/bin/dash"
        # skhd imports PATH from the login shell; keep home-manager scripts
        # (rofi-launch, toggle-darkmode, ...) reachable if that ever fails.
        .path "/etc/profiles/per-user/${systemArgs.username}/bin"

        .blacklist [
          "digital color meter"
        ]

        # Apps that want the real Ctrl: terminals, the launcher (ctrl+h/j/k/l),
        # virtual machines, and apps whose Mac version uses Ctrl like on Linux
        .define native_ctrl ["ghostty", "terminal", "nix", "utm", "vmware fusion", "screen sharing", "blender", "league of legends", "leagueoflegends"]

        .define toggle_scratchpad : yabai -m window --toggle {{1}} || {{2}}

        lcmd - return : open -na "${ghosttyApp}" --args --window-save-state=never --quit-after-last-window-closed=true
        lcmd - e : @toggle_scratchpad("yazi", "${pkgs.ghostty}/bin/ghostty --keybind='global:super+enter=unbind' --font-size=14 --title=scratchpad_yazi -e yazi")
        lcmd + shift - e : open ~/Desktop

        lcmd - d : rofi-launch search
        lcmd + shift - v : rofi-launch cliphist
        lcmd - m : rofi-launch emoji
        lcmd + shift - m : rofi-launch menubar
        lcmd + shift - o : rofi-launch obsidian
        lcmd + shift - g : rofi-launch gitlab
        lcmd + shift - d : toggle-darkmode
        lcmd + shift - return : rofi-launch ssh
        lcmd + shift - w : rofi-launch wallpaper
        lcmd - n : rofi-launch pins
        lcmd + shift - x : open-linear-ticket
        ${optionalString hasHeyComputer ''
          lcmd - a : hey-computer-viewer --ask
          lcmd + shift - a : rofi-launch history
          lcmd + ctrl - a : @toggle_scratchpad("hey_computer", "hey-computer-viewer --resume")
        ''}

        lcmd - q : yabai -m window --close
        lcmd + shift - q : rofi-launch power
        lcmd + ctrl - q : kill $(osascript -e 'tell application "System Events" to get unix id of first application process whose frontmost is true')

        # Notification Center: native hotkey 163 sits on ctrl+alt+shift+cmd+C, so
        # right command and Digital Color Meter (blacklisted) keep shift+cmd+C
        lcmd + shift - c | ctrl + alt + shift + cmd - c
        lcmd + shift - p : pick-color
        lcmd + ctrl - s : rofi-launch ocr

        lcmd - 0x2C | sound_down
        lcmd - 0x1E | sound_up

        lcmd + shift - 0x2C | brightness_down
        lcmd + shift - 0x1E | brightness_up

        # German characters
        fn - 0x29 : skhd -t "ö"
        fn - 0x27 : skhd -t "ä"
        fn - 0x21 : skhd -t "ü"
        fn - 0x1B : skhd -t "ß"
        fn + shift - 0x29 : skhd -t "Ö"
        fn + shift - 0x27 : skhd -t "Ä"
        fn + shift - 0x21 : skhd -t "Ü"
        fn + shift - 0x1B : skhd -t "ẞ"

        lcmd - 0x29 : skhd -t "ö"
        lcmd - 0x27 : skhd -t "ä"
        lcmd - 0x21 : skhd -t "ü"
        lcmd - 0x1B : skhd -t "ß"
        lcmd + shift - 0x29 : skhd -t "Ö"
        lcmd + shift - 0x27 : skhd -t "Ä"
        lcmd + shift - 0x21 : skhd -t "Ü"
        lcmd + shift - 0x1B : skhd -t "ẞ"

        # Other Shortcuts
        fn - f : skhd -t '`'
        fn - d : skhd -t "—"
        fn - 0x17 : skhd -t "€"

        fn - h : skhd -k "left"
        fn - k : skhd -k "up"
        fn - j : skhd -k "down"
        fn - l : skhd -k "right"

        f1 | brightness_down
        f2 | brightness_up
        shift - f1 | illumination_down
        shift - f2 | illumination_up

        ${optionalString (sideBrowser != null) ''f3 : @toggle_scratchpad("${sideBrowser.name}", "${showSideBrowser}")''}
        f8 : @toggle_scratchpad("spotify", "${pkgs.ghostty}/bin/ghostty --keybind='global:super+enter=unbind' --custom-shader=${../../../home-manager/modules/ghostty/retro-terminal-shader.glsl} --font-size=12 --background-opacity=0.85 --title=scratchpad_spotify -e spotify_player")
        lcmd - f8 : spotify-like
        shift - f8 : random-album-of-the-day

        f10 | mute
        lcmd - p | play
        lcmd - 0x2A | mute
        f11 | sound_down
        f12 | sound_up

        ctrl - f1 | f1
        ctrl - f2 | f2
        ctrl - f3 | f3
        ctrl - f4 | f4
        ctrl - f5 | f5
        ctrl - f6 | f6
        ctrl - f7 | f7
        ctrl - f8 | f8
        ctrl - f9 | f9
        ctrl - f10 | f10
        ctrl - f11 | f11
        ctrl - f12 | f12

        lcmd - f6 : open -a ScreenSaverEngine

        lcmd - h: yabai -m window --focus west || yabai -m display --focus west
        lcmd - j: yabai -m window --focus south || yabai -m display --focus south
        lcmd - k: yabai -m window --focus north || yabai -m display --focus north
        lcmd - l: yabai -m window --focus east || yabai -m display --focus east

        lcmd + ctrl - h : yabai -m window --resize left:-20:0 || yabai -m window --resize right:-20:0
        lcmd + ctrl - j : yabai -m window --resize bottom:0:20 || yabai -m window --resize top:0:20
        lcmd + ctrl - k : yabai -m window --resize top:0:-20 || yabai -m window --resize bottom:0:-20
        lcmd + ctrl - l : yabai -m window --resize right:20:0 || yabai -m window --resize left:20:0

        lcmd - g : ${zoomedOut}

        lcmd + shift - h : yabai -m window --warp west \
          || yabai -m window --display west && yabai -m display --focus west; ${zoomedOut} sync

        lcmd + shift - j : yabai -m window --warp south \
          || yabai -m window --display south && yabai -m display --focus south; ${zoomedOut} sync

        lcmd + shift - k : yabai -m window --warp north \
          || yabai -m window --display north && yabai -m display --focus north; ${zoomedOut} sync

        lcmd + shift - l : yabai -m window --warp east \
          || yabai -m window --display east && yabai -m display --focus east; ${zoomedOut} sync

        lcmd + lshift - space: yabai -m window --toggle float; ${zoomedOut} sync
        lcmd + alt - space : yabai -m space --layout "$(yabai -m query --spaces --space | jq -r 'if .type == "bsp" then "float" else "bsp" end')"; ${zoomedOut} sync
        lcmd + ctrl - t : yabai -m window --toggle split
        lcmd + shift - n : yabai -m space --display next || yabai -m space --display first; ${zoomedOut} sync

        lcmd + lshift - f: yabai -m window --toggle native-fullscreen
        lcmd + ctrl - f: yabai -m window --toggle zoom-fullscreen

        # Previous/next Space. The mouse wheel tilts send shift+ctrl+arrow, which
        # the Ctrl/Fn swap turns into shift+fn
        lcmd - right | ctrl + alt + shift + cmd - right
        lcmd - left | ctrl + alt + shift + cmd - left
        shift + fn - right | ctrl + alt + shift + cmd - right
        shift + fn - left | ctrl + alt + shift + cmd - left

        # Native Space hotkeys, see symbolic-hotkeys.nix
        ${concatMapStringsSep "\n" (n: "lcmd - ${toString n} | ctrl + alt + shift + cmd - ${toString n}") (range 1 9)}

        lcmd - 0 : yabai -m space --focus "$(yabai -m query --spaces | jq '(map(select(."has-focus" or .focused == 1))[0].index) as $i | if $i < 10 and length > 9 then 10 elif $i >= 10 and $i < length then $i + 1 else 9 end')" && ${focusUnderCursor}

        lcmd + shift - 1 : yabai -m window --space 1 && yabai -m space --focus 1 && ${focusUnderCursor}; ${zoomedOut} sync
        lcmd + shift - 2 : yabai -m window --space 2 && yabai -m space --focus 2 && ${focusUnderCursor}; ${zoomedOut} sync
        lcmd + shift - 3 : yabai -m window --space 3 && yabai -m space --focus 3 && ${focusUnderCursor}; ${zoomedOut} sync
        lcmd + shift - 4 : yabai -m window --space 4 && yabai -m space --focus 4 && ${focusUnderCursor}; ${zoomedOut} sync
        lcmd + shift - 5 : yabai -m window --space 5 && yabai -m space --focus 5 && ${focusUnderCursor}; ${zoomedOut} sync
        lcmd + shift - 6 : yabai -m window --space 6 && yabai -m space --focus 6 && ${focusUnderCursor}; ${zoomedOut} sync
        lcmd + shift - 7 : yabai -m window --space 7 && yabai -m space --focus 7 && ${focusUnderCursor}; ${zoomedOut} sync
        lcmd + shift - 8 : yabai -m window --space 8 && yabai -m space --focus 8 && ${focusUnderCursor}; ${zoomedOut} sync
        lcmd + shift - 9 : yabai -m window --space 9 && yabai -m space --focus 9 && ${focusUnderCursor}; ${zoomedOut} sync

        lcmd + ctrl - 1 : yabai -m space --focus 10 && ${focusUnderCursor}
        lcmd + ctrl - 2 : yabai -m space --focus 11 && ${focusUnderCursor}
        lcmd + ctrl - 3 : yabai -m space --focus 12 && ${focusUnderCursor}
        lcmd + ctrl - 4 : yabai -m space --focus 13 && ${focusUnderCursor}
        lcmd + ctrl - 5 : yabai -m space --focus 14 && ${focusUnderCursor}
        lcmd + ctrl - 6 : yabai -m space --focus 15 && ${focusUnderCursor}
        lcmd + ctrl - 7 : yabai -m space --focus 16 && ${focusUnderCursor}
        lcmd + ctrl - 8 : yabai -m space --focus 17 && ${focusUnderCursor}
        lcmd + ctrl - 9 : yabai -m space --focus 18 && ${focusUnderCursor}

        lcmd + ctrl + shift - 1 : yabai -m window --space 10 && yabai -m space --focus 10 && ${focusUnderCursor}; ${zoomedOut} sync
        lcmd + ctrl + shift - 2 : yabai -m window --space 11 && yabai -m space --focus 11 && ${focusUnderCursor}; ${zoomedOut} sync
        lcmd + ctrl + shift - 3 : yabai -m window --space 12 && yabai -m space --focus 12 && ${focusUnderCursor}; ${zoomedOut} sync
        lcmd + ctrl + shift - 4 : yabai -m window --space 13 && yabai -m space --focus 13 && ${focusUnderCursor}; ${zoomedOut} sync
        lcmd + ctrl + shift - 5 : yabai -m window --space 14 && yabai -m space --focus 14 && ${focusUnderCursor}; ${zoomedOut} sync
        lcmd + ctrl + shift - 6 : yabai -m window --space 15 && yabai -m space --focus 15 && ${focusUnderCursor}; ${zoomedOut} sync
        lcmd + ctrl + shift - 7 : yabai -m window --space 16 && yabai -m space --focus 16 && ${focusUnderCursor}; ${zoomedOut} sync
        lcmd + ctrl + shift - 8 : yabai -m window --space 17 && yabai -m space --focus 17 && ${focusUnderCursor}; ${zoomedOut} sync
        lcmd + ctrl + shift - 9 : yabai -m window --space 18 && yabai -m space --focus 18 && ${focusUnderCursor}; ${zoomedOut} sync

        # Linux-style Ctrl shortcuts in Mac apps
        ${ctrlAsCmd}
      '';
    };
  };
}
