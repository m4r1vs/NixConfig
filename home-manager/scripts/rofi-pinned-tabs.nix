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

  fallbackIcon =
    if host.isDarwin
    then "globe"
    else "web-browser";

  rofiFlags =
    if host.isDarwin
    then ''-dmenu -i -format i -markup-rows -show-icons -p "Pinned Tabs" -theme-str "entry {placeholder: \"Jump to Pinned Tab...\";padding: 10 10 0 4;}"''
    else ''-dmenu -i -format i -markup-rows -show-icons -matching fuzzy -sort -sorting-method fzf-v2 -p "Pinned Tabs" -theme-str "entry {placeholder: \"Jump to Pinned Tab...\";padding: 10 10 0 4;}"'';

  # On Linux, Rofi 2.x supports `\0display\x1f`, letting us:
  # 1. Keep raw Pango `<span ...>` markup out of the matchable text (so queries never match markup tags).
  # 2. Prefix the displayed URL with U+2060 (Word Joiner, non-whitespace) so `fzf-v2` gives tab-name
  #    word starts `bonusBoundaryWhite` (10) while URL matches get `bonusBoundary` (8) / `Delimiter` (9),
  #    ensuring tab-name matches strictly outrank URL matches regardless of URL length.
  # On macOS, RofiDarwin strips markup internally and does not implement the `display` row option.
  jqRowExpr =
    if host.isDarwin
    then ''
      | (
          ($name | esc)
          + (if $url_short != "" then " <span weight=\u0027regular\u0027 size=\u0027small\u0027 alpha=\u002755%\u0027> " + ($url_short | esc) + "</span>" else "" end)
        ) as $row
      | $row + "\u0000icon\u001f" + $icon + (if $url_clean != $url_short then "\u001fmeta\u001f" + $url_clean else "" end)
    ''
    else ''
      | (
          ($name | esc)
          + (if $url_short != "" then " <span weight=\u0027regular\u0027 size=\u0027small\u0027 alpha=\u002755%\u0027> \u2060" + ($url_short | esc) + "</span>" else "" end)
        ) as $disp
      | $name + "\u0000display\u001f" + $disp + "\u001ficon\u001f" + $icon + (if $url_clean != "" then "\u001fmeta\u001f" + $url_clean else "" end)
    '';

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

        # Hide the currently active tab from results
        tabs_json=$(jq -c '[.tabs[] | select(.active != true)]' <<<"$raw_json")
        count=$(jq 'length' <<<"$tabs_json")
        if [ "$count" -eq 0 ]; then
          ${scripts.nixos-notify} -u low -t 2000 -h string:synchronous:rofi-pinned-tabs -e "Pinned Tabs" "No other pinned tabs found." || true
          exit 0
        fi

        # Pipe jq directly into rofi so bash command substitution never strips NUL (\0) row delimiters.
        # Show only the pinned tab name + smaller muted URL (stripped of query/fragment) with favicon.
        choice_idx=$(
          jq -r --arg fallback ${lib.escapeShellArg fallbackIcon} '
            def esc:
              tostring
              | gsub("&"; "&amp;")
              | gsub("<"; "&lt;")
              | gsub(">"; "&gt;")
              | gsub("\""; "&quot;");
            def clean:
              tostring | gsub("[\u0000-\u001f\r\n]+"; " ") | gsub("  +"; " ") | gsub("^ +| +$"; "");
            def strip_url:
              clean
              | sub("^https?://"; "")
              | sub("^www\\."; "")
              | sub("/+$"; "");
            def pretty_url:
              strip_url
              | sub("[?#].*$"; "")
              | sub("/+$"; "")
              | if length > 56 then .[0:55] + "…" else . end;

            .[]
            | (.customLabel // .label // .url // "Untitled" | clean) as $name
            | (.url // "" | strip_url) as $url_clean
            | (.url // "" | pretty_url) as $url_short
            | (.iconPath // "" | clean) as $icon_path
            | (if $icon_path != "" then $icon_path else $fallback end) as $icon
            ${jqRowExpr}
          ' <<<"$tabs_json" | ${pkgs.rofi}/bin/rofi ${rofiFlags} || true
        )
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
