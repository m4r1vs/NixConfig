{
  lib,
  config,
  pkgs,
  systemArgs,
  ...
}:
with lib; let
  cfg = config.services.configured.yabai;
  focusUnderCursor = pkgs.writeShellScript "focus_under_cursor" ''
    if yabai -m query --windows --space |
        ${pkgs.jq}/bin/jq -er 'map(select(."has-focus")) | length == 0' >/dev/null; then
      yabai -m window --focus mouse 2>/dev/null || true
    fi
  '';
  # Hyprland's SUPER+G ("zoomed out": large outer gaps) per Space: on a tiled
  # Space, padding shrinks the tiled area to a fixed rectangle, 70,90 from the
  # display's corner: 1200x1020 on displays up to 1800 wide, and on larger
  # ones 1907x1236 per 2560x1440, scaled with the display. Pressing again
  # restores the default padding. On a floating Space the focused window is
  # put into that rectangle. `zoomed_out on <space>` only zooms out (startup).
  zoomedOut = pkgs.writeShellScript "zoomed_out" ''
    jq=${pkgs.jq}/bin/jq
    mode=''${1:-toggle}
    space=$(yabai -m query --spaces --space ''${2:-}) || exit 1
    index=$(printf '%s' "$space" | "$jq" -r .index)
    type=$(printf '%s' "$space" | "$jq" -r .type)
    set -- $(
      yabai -m query --displays --space "$index" |
        "$jq" -r '.frame | "\(.x | round) \(.y | round) \(.w | round) \(.h | round)"'
    )
    [ "$#" -eq 4 ] || exit 1
    dx=$1 dy=$2 dw=$3 dh=$4

    x=70
    y=90
    if [ "$dw" -le 1800 ]; then
      w=1200
      h=1020
    else
      w=$(((dw * 1907 + 1280) / 2560))
      h=$(((dh * 1236 + 720) / 1440))
    fi

    if [ "$mode" = toggle ] && [ "$type" != bsp ]; then
      yabai -m window --move "abs:$((dx + x)):$((dy + y))" && exec yabai -m window --resize "abs:$w:$h"
    fi

    left_default=$(yabai -m config left_padding)
    if [ "$mode" = toggle ] && [ "$(yabai -m config --space "$index" left_padding)" != "$left_default" ]; then
      exec yabai -m space "$index" --padding \
        "abs:$(yabai -m config top_padding):$(yabai -m config bottom_padding):$left_default:$(yabai -m config right_padding)"
    fi

    # yabai pads from the visible frame (below the menu bar, beside a shown
    # Dock); read its insets from AppKit for the screen of this Space
    set -- $(
      /usr/bin/osascript -l JavaScript -e '
        ObjC.import("AppKit");
        function run(argv) {
          const screens = $.NSScreen.screens;
          for (let i = 0; i < screens.count; i++) {
            const f = screens.objectAtIndex(i).frame, v = screens.objectAtIndex(i).visibleFrame;
            if (Math.round(f.origin.x) == argv[0] && Math.round(f.size.width) == argv[1])
              return [f.origin.y + f.size.height - v.origin.y - v.size.height, v.origin.y - f.origin.y,
                      v.origin.x - f.origin.x, f.origin.x + f.size.width - v.origin.x - v.size.width]
                .map(Math.ceil).join(" ");
          }
          return "0 0 0 0";
        }' "$dx" "$dw" 2>/dev/null
    )
    [ "$#" -eq 4 ] || set -- 0 0 0 0
    clamp() { [ "$1" -gt 0 ] && echo "$1" || echo 0; }
    exec yabai -m space "$index" --padding \
      "abs:$(clamp $((y - $1))):$(clamp $((dh - y - h - $2))):$(clamp $((x - $3))):$(clamp $((dw - x - w - $4)))"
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
            yabai -m rule --add app="^RofiDarwin$" manage=off
            yabai -m rule --add app="^MenubarCompat$" manage=off
            yabai -m rule --add app="^mpv$" manage=off

            yabai -m rule --add app="^TV$" title="^.{3,}$" manage=off # match any Apple TV Window with more than 2 letters (should apply to the popout player)
            yabai -m rule --add app="^Gemini$" title="^Gemini Mini Chat.*$" manage=off # Gemini App mini chat
            yabai -m rule --add title="^General$" manage=off # most of apple settings windows are named "General"

            yabai -m rule --add title="^scratchpad_yazi$" scratchpad=yazi grid=11:11:1:1:9:9
            yabai -m rule --add title="^scratchpad_spotify$" scratchpad=spotify grid=11:11:2:1:7:9
            ${optionalString (sideBrowser != null) ''yabai -m rule --add app=${escapeShellArg sideBrowser.darwin.app} subrole="^AXStandardWindow$" scratchpad=${sideBrowser.name} grid=${sideBrowserGrid}''}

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

            TARGET_SPACES=9
            CURRENT_SPACES=$(yabai -m query --spaces | jq 'length')
            if [ "$CURRENT_SPACES" -lt "$TARGET_SPACES" ]; then
              SPACES_TO_CREATE=$((TARGET_SPACES - CURRENT_SPACES))
              for ((i=0; i<SPACES_TO_CREATE; i++)); do
                yabai -m space --create
              done
            fi

            ${applySpaceRules}
            # The scratch Spaces start zoomed out (cmd-g toggles)
            for space in 4 5 6 7 8; do
              ${zoomedOut} on "$space"
            done
            while true; do
              yabai -m config focus_follows_mouse autofocus
              sleep 60
            done
          '';
        enableScriptingAddition = true;
      };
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

        lcmd - q : yabai -m window --close
        lcmd + shift - q : rofi-launch power
        lcmd + ctrl - q : kill $(osascript -e 'tell application "System Events" to get unix id of first application process whose frontmost is true')

        # Notification Center: native hotkey 163 sits on ctrl+alt+shift+cmd+C, so
        # right command and Digital Color Meter (blacklisted) keep shift+cmd+C
        lcmd + shift - c | ctrl + alt + shift + cmd - c
        lcmd + shift - p : open -a "Digital Color Meter"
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

        lcmd - 0x29 : skhd -t "ö"
        lcmd - 0x27 : skhd -t "ä"
        lcmd - 0x21 : skhd -t "ü"
        lcmd - 0x1B : skhd -t "ß"
        lcmd + shift - 0x29 : skhd -t "Ö"
        lcmd + shift - 0x27 : skhd -t "Ä"
        lcmd + shift - 0x21 : skhd -t "Ü"

        # Other Shortcuts
        fn - f : skhd -t "\`\`\`"
        fn - m : skhd -t "marius.niveri@gmail.com"
        fn - 0x2C : skhd -t "–"
        fn + shift - 0x2C : skhd -t "—"
        fn - e : skhd -t "€"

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
          || yabai -m window --display west && yabai -m display --focus west

        lcmd + shift - j : yabai -m window --warp south \
          || yabai -m window --display south && yabai -m display --focus south

        lcmd + shift - k : yabai -m window --warp north \
          || yabai -m window --display north && yabai -m display --focus north

        lcmd + shift - l : yabai -m window --warp east \
          || yabai -m window --display east && yabai -m display --focus east

        lcmd + lshift - space: yabai -m window --toggle float
        lcmd + alt - space : yabai -m space --layout "$(yabai -m query --spaces --space | jq -r 'if .type == "bsp" then "float" else "bsp" end')"
        lcmd + ctrl - t : yabai -m window --toggle split
        lcmd + shift - n : yabai -m space --display next || yabai -m space --display first

        lcmd + lshift - f: yabai -m window --toggle zoom-fullscreen
        lcmd + ctrl - f: yabai -m window --toggle native-fullscreen

        shift + fn - right | lcmd - right
        shift + fn - left | lcmd - left

        lcmd - 0 : yabai -m space --focus "$(yabai -m query --spaces | jq '(map(select(."has-focus" or .focused == 1))[0].index) as $i | if $i < 10 and length > 9 then 10 elif $i >= 10 and $i < length then $i + 1 else 9 end')" && ${focusUnderCursor}

        lcmd + shift - 1 : yabai -m window --space 1 && yabai -m space --focus 1 && ${focusUnderCursor}
        lcmd + shift - 2 : yabai -m window --space 2 && yabai -m space --focus 2 && ${focusUnderCursor}
        lcmd + shift - 3 : yabai -m window --space 3 && yabai -m space --focus 3 && ${focusUnderCursor}
        lcmd + shift - 4 : yabai -m window --space 4 && yabai -m space --focus 4 && ${focusUnderCursor}
        lcmd + shift - 5 : yabai -m window --space 5 && yabai -m space --focus 5 && ${focusUnderCursor}
        lcmd + shift - 6 : yabai -m window --space 6 && yabai -m space --focus 6 && ${focusUnderCursor}
        lcmd + shift - 7 : yabai -m window --space 7 && yabai -m space --focus 7 && ${focusUnderCursor}
        lcmd + shift - 8 : yabai -m window --space 8 && yabai -m space --focus 8 && ${focusUnderCursor}
        lcmd + shift - 9 : yabai -m window --space 9 && yabai -m space --focus 9 && ${focusUnderCursor}

        lcmd + ctrl - 1 : yabai -m space --focus 10 && ${focusUnderCursor}
        lcmd + ctrl - 2 : yabai -m space --focus 11 && ${focusUnderCursor}
        lcmd + ctrl - 3 : yabai -m space --focus 12 && ${focusUnderCursor}
        lcmd + ctrl - 4 : yabai -m space --focus 13 && ${focusUnderCursor}
        lcmd + ctrl - 5 : yabai -m space --focus 14 && ${focusUnderCursor}
        lcmd + ctrl - 6 : yabai -m space --focus 15 && ${focusUnderCursor}
        lcmd + ctrl - 7 : yabai -m space --focus 16 && ${focusUnderCursor}
        lcmd + ctrl - 8 : yabai -m space --focus 17 && ${focusUnderCursor}
        lcmd + ctrl - 9 : yabai -m space --focus 18 && ${focusUnderCursor}

        lcmd + ctrl + shift - 1 : yabai -m window --space 10 && yabai -m space --focus 10 && ${focusUnderCursor}
        lcmd + ctrl + shift - 2 : yabai -m window --space 11 && yabai -m space --focus 11 && ${focusUnderCursor}
        lcmd + ctrl + shift - 3 : yabai -m window --space 12 && yabai -m space --focus 12 && ${focusUnderCursor}
        lcmd + ctrl + shift - 4 : yabai -m window --space 13 && yabai -m space --focus 13 && ${focusUnderCursor}
        lcmd + ctrl + shift - 5 : yabai -m window --space 14 && yabai -m space --focus 14 && ${focusUnderCursor}
        lcmd + ctrl + shift - 6 : yabai -m window --space 15 && yabai -m space --focus 15 && ${focusUnderCursor}
        lcmd + ctrl + shift - 7 : yabai -m window --space 16 && yabai -m space --focus 16 && ${focusUnderCursor}
        lcmd + ctrl + shift - 8 : yabai -m window --space 17 && yabai -m space --focus 17 && ${focusUnderCursor}
        lcmd + ctrl + shift - 9 : yabai -m window --space 18 && yabai -m space --focus 18 && ${focusUnderCursor}
      '';
    };
  };
}
