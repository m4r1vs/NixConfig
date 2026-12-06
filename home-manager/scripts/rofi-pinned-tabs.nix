{
  pkgs,
  lib,
  host,
  config,
  systemArgs,
  scripts,
  helpers,
  ...
}: let
  ctl = "${pkgs.nixos-browser-extension.browser-ctl}/bin/nixos-browser-ctl";
  hmCfg = config.home-manager.users.${systemArgs.username};
  resolvedBrowsers = hmCfg.programs.configured.browser.resolved.all or [];
  windowClassCases =
    lib.concatMapStringsSep "\n" (b: ''
      ${lib.escapeShellArg b.name}) win_class=${lib.escapeShellArg b.windowClass} ;;
    '')
    resolvedBrowsers;

  rofiFlags =
    if host.isDarwin
    then ''-dmenu -i -format i -markup-rows -p "Pinned Tabs" -theme-str "entry {placeholder:\"Jump to Pinned Tab...\";}element-icon{enabled:false;}icon-current-entry{enabled:false;}inputbar{padding: 0 0 0 42;}"''
    else ''-dmenu -i -format i -markup-rows -matching fuzzy -p "Pinned Tabs" -theme-str "entry {placeholder:\"Jump to Pinned Tab...\";}element-icon{enabled:false;}icon-current-entry{enabled:false;}inputbar{padding: 0 0 0 42;}mainbox{padding: 24% 22%;}"'';

  focusBrowserSnippet =
    if host.isDarwin
    then ''
      if [ "$browser" = "zen" ]; then
        /usr/bin/open -a "Zen Browser (Beta)" >/dev/null 2>&1 || /usr/bin/open -a "Zen Browser" >/dev/null 2>&1 || true
      fi
    ''
    else ''
      win_class=""
      case "$browser" in
        ${windowClassCases}
      esac
      if [ -n "$win_class" ]; then
        hyprctl dispatch focuswindow "class:^($win_class)$" >/dev/null 2>&1 || true
      fi
    '';
in {
  rofi-pinned-tabs = helpers.mkScript {
    name = "rofi-pinned-tabs";
    runtimeInputs =
      [
        pkgs.coreutils
        pkgs.jq
      ]
      ++ lib.optionals (!host.isDarwin) [
        pkgs.hyprland
      ];
    text =
      # bash
      ''
        raw_json=$("${ctl}" list-pinned-tabs --json 2>/dev/null || true)
        if [ -z "$raw_json" ] || ! jq -e '.ok == true and (.tabs | type == "array")' >/dev/null 2>&1 <<<"$raw_json"; then
          err_msg=$(jq -r '.error // "No browser connected to nixos-browser-ctl"' <<<"$raw_json" 2>/dev/null || printf 'No browser connected to nixos-browser-ctl')
          ${scripts.nixos-notify} -u low -t 2500 -h string:synchronous:rofi-pinned-tabs -e "Pinned Tabs" "$err_msg" || true
          exit 0
        fi

        tabs_json=$(jq -c '.tabs' <<<"$raw_json")
        count=$(jq 'length' <<<"$tabs_json")
        if [ "$count" -eq 0 ]; then
          ${scripts.nixos-notify} -u low -t 2000 -h string:synchronous:rofi-pinned-tabs -e "Pinned Tabs" "No pinned tabs found." || true
          exit 0
        fi

        # Format Pango rows with hidden \0meta\x1f containing custom name, space, folder, page title, and URL
        # so fuzzy search hits any field while keeping each row crisp and readable.
        rofi_input=$(jq -r '
          def esc:
            tostring
            | gsub("&"; "&amp;")
            | gsub("<"; "&lt;")
            | gsub(">"; "&gt;")
            | gsub("\""; "&quot;");
          def clean:
            tostring | gsub("[\u0000-\u001f\r\n]+"; " ") | gsub("  +"; " ") | gsub("^ +| +$"; "");
          def pretty_url:
            clean
            | sub("^https?://"; "")
            | sub("^www\\."; "")
            | sub("/+$"; "")
            | if length > 56 then .[0:55] + "…" else . end;

          .[]
          | (.label // .title // .url // "Untitled" | clean) as $label
          | (.customLabel // "" | clean) as $custom
          | (.title // "" | clean) as $title
          | (.spaceName // "" | clean) as $space
          | (.folderPath // "" | clean) as $folder
          | (.url // "" | clean) as $url
          | ($url | pretty_url) as $url_short
          | ([ $space, $folder ] | map(select(. != "")) | join(" › ")) as $loc
          | (if .active then "● " elif .discarded then "○ " else "" end) as $prefix
          | (
              (if .discarded then "<span alpha=\u002778%\u0027>" + ($prefix + $label | esc) + "</span>"
               else "<b>" + ($prefix + $label | esc) + "</b>" end)
              + (if $loc != "" then "  <span alpha=\u002765%\u0027 size=\u0027small\u0027>" + ($loc | esc) + "</span>" else "" end)
              + (if $url_short != "" then "  <span alpha=\u002745%\u0027 size=\u0027small\u0027>" + ($url_short | esc) + "</span>" else "" end)
            ) as $row
          | ([ $custom, $label, $space, $folder, $title, $url ] | map(select(. != "")) | join(" ")) as $meta
          | $row + "\u0000meta\u001f" + $meta
        ' <<<"$tabs_json")

        choice_idx=$(printf '%s\n' "$rofi_input" | ${pkgs.rofi}/bin/rofi ${rofiFlags} || true)
        if ! [[ "$choice_idx" =~ ^[0-9]+$ ]]; then
          exit 0
        fi

        selected=$(jq -c --argjson idx "$choice_idx" '.[$idx] // empty' <<<"$tabs_json")
        if [ -z "$selected" ]; then
          exit 0
        fi

        browser=$(jq -r '.browser // ""' <<<"$selected")
        tab_id=$(jq -r '.id // ""' <<<"$selected")
        if [ -z "$tab_id" ]; then
          exit 0
        fi

        if [ -n "$browser" ]; then
          ref="$browser:$tab_id"
        else
          ref="$tab_id"
        fi

        "${ctl}" focus-tab "$ref" >/dev/null 2>&1 || {
          ${scripts.nixos-notify} -u low -t 2500 -h string:synchronous:rofi-pinned-tabs -e "Pinned Tabs" "Failed to switch to tab $ref" || true
          exit 1
        }

        ${focusBrowserSnippet}
      '';
  };
}
