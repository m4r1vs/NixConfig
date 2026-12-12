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
        if [ -n "''${XDG_RUNTIME_DIR:-}" ]; then
          bridge_dir="''${XDG_RUNTIME_DIR}/nixos-browser-bridge"
          cache_dir="''${XDG_RUNTIME_DIR}/rofi-pinned-tabs"
        else
          uid_val="''${UID:-$(id -u)}"
          tmp_base="''${TMPDIR:-/tmp}"
          tmp_base="''${tmp_base%/}"
          bridge_dir="''${tmp_base}/nixos-browser-bridge-''${uid_val}"
          cache_dir="''${tmp_base}/rofi-pinned-tabs-''${uid_val}"
        fi

        cache_rows="$cache_dir/rows"
        cache_refs="$cache_dir/refs"
        cache_stamp="$cache_dir/stamp"
        lock_dir="$cache_dir/refresh.lock"
        refresh_err=""

        compute_stamp() {
          local socks=()
          shopt -s nullglob
          socks=("$bridge_dir"/bridge-*.sock)
          shopt -u nullglob
          printf '%s|%s' "$0" "''${socks[*]}"
        }

        refresh_cache() {
          local wait_for_lock="''${1:-0}"
          refresh_err=""
          mkdir -p "$cache_dir"
          chmod 700 "$cache_dir" 2>/dev/null || true

          # Atomic mkdir lock; wait briefly on foreground cold-cache calls or clear stale locks.
          if ! mkdir "$lock_dir" 2>/dev/null; then
            local waited=0
            while [ -d "$lock_dir" ]; do
              local lock_pid=""
              if [ -r "$lock_dir/pid" ]; then
                IFS= read -r lock_pid <"$lock_dir/pid" || true
              fi
              if [ -z "$lock_pid" ]; then
                # Brief grace window for a concurrent holder still writing $lock_dir/pid.
                sleep 0.05
                if [ -r "$lock_dir/pid" ]; then
                  IFS= read -r lock_pid <"$lock_dir/pid" || true
                fi
              fi
              if [ -n "$lock_pid" ] && kill -0 "$lock_pid" 2>/dev/null; then
                if [ "$wait_for_lock" -eq 0 ]; then
                  return 3
                fi
                if [ "$waited" -ge 30 ]; then
                  refresh_err="Still refreshing pinned tabs, try again in a moment."
                  return 3
                fi
                sleep 0.1
                waited=$((waited + 1))
                continue
              fi
              rm -rf "$lock_dir" 2>/dev/null || true
              break
            done
            if [ "$wait_for_lock" -eq 1 ] && [ -s "$cache_rows" ] && [ -s "$cache_refs" ] && [ -r "$cache_stamp" ]; then
              local new_stamp=""
              IFS= read -r new_stamp <"$cache_stamp" || true
              if [ "$new_stamp" = "$(compute_stamp)" ]; then
                return 0
              fi
            fi
            if ! mkdir "$lock_dir" 2>/dev/null; then
              refresh_err="Still refreshing pinned tabs, try again in a moment."
              return 3
            fi
          fi
          printf '%s\n' "$$" >"$lock_dir/pid"

          local raw_json tmp_refs="" tmp_rows="" tmp_stamp=""
          raw_json=$("${ctl}" list-pinned-tabs --json 2>/dev/null || true)
          if [ -z "$raw_json" ]; then
            refresh_err="No browser connected to nixos-browser-ctl"
            rm -rf "$lock_dir" 2>/dev/null || true
            return 1
          fi

          tmp_refs=$(mktemp "$cache_dir/.refs.XXXXXX")
          tmp_rows=$(mktemp "$cache_dir/.rows.XXXXXX")
          tmp_stamp=$(mktemp "$cache_dir/.stamp.XXXXXX")

          if ! jq -r '
            if (
              .ok == true
              and (.tabs | type == "array")
              and (((.browsers // []) | length == 0) or ((.browsers // []) | any(.ok == true)))
            ) then
              .tabs[]
              | ((.browser // "") as $b | (.id // "" | tostring) as $id | if $b != "" then $b + ":" + $id else $id end)
            else
              error("invalid")
            end
          ' <<<"$raw_json" >"$tmp_refs" 2>/dev/null; then
            refresh_err=$(jq -r '.error // ([(.browsers // [])[] | select(.ok == false) | .error // empty][0]) // "Failed to query pinned tabs from browser"' <<<"$raw_json" 2>/dev/null || printf 'No browser connected to nixos-browser-ctl')
            rm -f "$tmp_refs" "$tmp_rows" "$tmp_stamp" 2>/dev/null || true
            rm -rf "$lock_dir" 2>/dev/null || true
            return 1
          fi

          if [ ! -s "$tmp_refs" ]; then
            rm -f "$tmp_refs" "$tmp_rows" "$tmp_stamp" "$cache_refs" "$cache_rows" "$cache_stamp" 2>/dev/null || true
            rm -rf "$lock_dir" 2>/dev/null || true
            return 2
          fi

          # Render rows directly to disk so bash never strips NUL (\0) row delimiters.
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

            .tabs[]
            | (.customLabel // .label // .url // "Untitled" | clean) as $name
            | (.url // "" | strip_url) as $url_clean
            | (.url // "" | pretty_url) as $url_short
            | (.iconPath // "" | clean) as $icon_path
            | (if $icon_path != "" then $icon_path else $fallback end) as $icon
            ${jqRowExpr}
          ' <<<"$raw_json" >"$tmp_rows"

          compute_stamp >"$tmp_stamp"
          printf '\n' >>"$tmp_stamp"

          mv -f "$tmp_refs" "$cache_refs"
          mv -f "$tmp_rows" "$cache_rows"
          mv -f "$tmp_stamp" "$cache_stamp"
          rm -rf "$lock_dir" 2>/dev/null || true
          return 0
        }

        if [ "''${1:-}" = "--refresh" ]; then
          refresh_cache 0 || true
          exit 0
        fi

        # Zero-fork cache validity check (invalidates automatically on script rebuild or Zen restart).
        shopt -s nullglob
        socks=("$bridge_dir"/bridge-*.sock)
        shopt -u nullglob
        current_stamp="''${0}|''${socks[*]}"

        cached_stamp=""
        if [ -r "$cache_stamp" ]; then
          IFS= read -r cached_stamp <"$cache_stamp" || true
        fi

        need_bg_refresh=1
        if [ ! -s "$cache_rows" ] || [ ! -s "$cache_refs" ] || [ "$cached_stamp" != "$current_stamp" ]; then
          rc=0
          refresh_cache 1 || rc=$?
          if [ "$rc" -eq 2 ]; then
            ${scripts.nixos-notify} -u low -i ${../../assets/nix-flake/with-notebook.png} -t 2000 -h string:synchronous:rofi-pinned-tabs -e "Pinned Tabs" "No pinned tabs found." || true
            exit 0
          elif [ "$rc" -ne 0 ] || [ ! -s "$cache_rows" ] || [ ! -s "$cache_refs" ]; then
            ${scripts.nixos-notify} -u low -i ${../../assets/nix-flake/panicked.png} -t 2500 -h string:synchronous:rofi-pinned-tabs -e "Pinned Tabs" "''${refresh_err:-No browser connected to nixos-browser-ctl}" || true
            exit 0
          fi
          need_bg_refresh=0
        fi

        # Snapshot refs in memory (<1ms, zero forks) before Rofi runs.
        mapfile -t refs <"$cache_refs"

        choice_idx=$(
          ${pkgs.rofi}/bin/rofi ${rofiFlags} <"$cache_rows" || true
        )

        focus_rc=0
        if [[ "$choice_idx" =~ ^[0-9]+$ ]] && [ "$choice_idx" -lt "''${#refs[@]}" ]; then
          ref="''${refs[$choice_idx]}"
          if [ -n "$ref" ]; then
            browser=""
            if [[ "$ref" == *:* ]]; then
              browser="''${ref%%:*}"
            fi

            if "${ctl}" focus-tab "$ref" >/dev/null 2>&1; then
              ${focusBrowserSnippet}
            else
              ${scripts.nixos-notify} -u low -i ${../../assets/nix-flake/panicked.png} -t 2500 -h string:synchronous:rofi-pinned-tabs -e "Pinned Tabs" "Failed to switch to tab $ref" || true
              focus_rc=1
            fi
          fi
        fi

        # Lazily refresh the cache in the background for the next invocation.
        if [ "$need_bg_refresh" -eq 1 ] || [ "$focus_rc" -ne 0 ]; then
          ("$0" --refresh </dev/null >/dev/null 2>&1 &)
        fi

        exit "$focus_rc"
      '';
  };
}
