/*
Invoked by nixos-browser-host when the user clicks "Ask Computer…" in a
browser right-click context menu (page / selection / link).

Reads PageContextPayload JSON from stdin, writes a 0600 Markdown context file
under $XDG_RUNTIME_DIR/hey-computer-browser/ (or per-user $TMPDIR on macOS;
kept on exit so `hey-computer ask -f` can read it when Rofi submits; files
older than 10 min are pruned on the next call), and launches `rofi-launch ask`
detached (in its own systemd user scope on Linux, or detached via nohup on
macOS) with all inherited pipe FDs closed so nixos-browser-host returns right
away.
*/
{
  pkgs,
  lib,
  scripts,
  helpers,
  host,
  ...
}: let
  hcCopy = helpers.heyComputerCopy;
in {
  browser-ask-computer = helpers.mkScript {
    name = "browser-ask-computer";
    runtimeInputs =
      [
        pkgs.coreutils
        pkgs.findutils
        pkgs.jq
      ]
      ++ lib.optionals (!host.isDarwin) [
        pkgs.hyprland
        pkgs.systemd
      ];
    text =
      # bash
      ''
        umask 077

        payload="$(cat)"
        if [ -z "$payload" ] || ! jq -e 'type == "object"' >/dev/null 2>&1 <<<"$payload"; then
          printf '{"ok":false,"error":"Invalid or empty page-context payload on stdin"}\n'
          exit 1
        fi

        ${
          if host.isDarwin
          then ''
            base_dir="''${XDG_RUNTIME_DIR:-''${TMPDIR:-/tmp}}"
            ctx_dir="''${base_dir%/}/hey-computer-browser-$(id -u)"
          ''
          else ''
            ctx_dir="''${XDG_RUNTIME_DIR:-/tmp}/hey-computer-browser"
          ''
        }
        mkdir -p "$ctx_dir"
        chmod 700 "$ctx_dir"
        find "$ctx_dir" -maxdepth 1 -type f -name 'ask-*.md' -mmin +10 -delete 2>/dev/null || true

        ctx_file="$ctx_dir/ask-$(date +%Y%m%d-%H%M%S)-$$.md"

        jq -r '
          def s($v): ($v // "" | tostring);
          def trim($v): s($v) | gsub("^[[:space:]]+|[[:space:]]+$"; "");
          def clean_line($v): s($v) | gsub("[[:space:][:cntrl:]]+"; " ") | gsub("^ +| +$"; "");

          (clean_line(.contextKind) | if . == "" then "page" else . end) as $kind
          | clean_line(.browser) as $browser
          | (if (.tabId | type) == "number" then (.tabId | tostring) else "" end) as $tab_id
          | (if $browser != "" and $tab_id != "" then "\($browser):\($tab_id)" else $tab_id end) as $tab_ref
          | clean_line(.containerName) as $space
          | clean_line(.title) as $title
          | clean_line(.url) as $url
          | clean_line(.linkUrl) as $link_url
          | trim(.selectionText) as $sel
          | trim(.selectionContext) as $sel_ctx
          | trim(.markdown) as $md
          | (if $md != "" then $md else trim(.text) end) as $raw_body
          | 16384 as $max_chars
          | (if ($raw_body | length) > $max_chars then true else false end) as $truncated
          | (if $truncated then $raw_body[0:$max_chars] else $raw_body end) as $body

          | [
              "# Browser Context (\($kind))",
              "",
              (if $browser != "" and $tab_ref != "" then "- **Browser:** \($browser) (tab `\($tab_ref)`)"
               elif $browser != "" then "- **Browser:** \($browser)"
               else empty end),
              (if $space != "" then "- **Space:** \($space)" else empty end),
              (if $title != "" then "- **Title:** \($title)" else empty end),
              (if $url != "" then "- **URL:** \($url)" else empty end),
              (if $link_url != "" then "- **Clicked Link:** \($link_url)" else empty end),
              (if $sel != "" then
                "",
                "## Selected Text",
                "",
                $sel
               else empty end),
              (if $sel_ctx != "" then
                "",
                "### Surrounding Context",
                "",
                $sel_ctx
               else empty end),
              (if $body != "" then
                "",
                "## Page Excerpt",
                "",
                $body,
                (if $truncated then
                  "",
                  (if $tab_ref != "" then
                    "[excerpt truncated at \($max_chars) chars; run `hey-computer browser read \($tab_ref)` for full page]"
                   else
                    "[excerpt truncated at \($max_chars) chars]"
                   end)
                 else empty end)
               else empty end)
            ]
          | join("\n")
        ' <<<"$payload" > "$ctx_file"
        chmod 600 "$ctx_file"

        prompt_prefix=$(jq -r '
          def clean($v): ($v // "" | tostring | gsub("[[:space:][:cntrl:]]+"; " ") | gsub("^ +| +$"; ""));
          def trunc($v; $n): clean($v) as $t | if ($t | length) > $n then ($t[0:$n] + "…") else $t end;
          def short_url($u): clean($u) | sub("^https?://(www\\.)?"; "");

          clean(.contextKind) as $kind
          | clean(.selectionText) as $sel
          | short_url(.linkUrl) as $link
          | clean(.title) as $title
          | short_url(.url) as $url
          | if $kind == "selection" and $sel != "" then
              "${hcCopy.ask} about \"\(trunc($sel; 40))\"…"
            elif $kind == "link" and $link != "" then
              "${hcCopy.ask} about \(trunc($link; 48))…"
            elif $title != "" then
              "${hcCopy.ask} about \(trunc($title; 48))…"
            elif $url != "" then
              "${hcCopy.ask} about \(trunc($url; 48))…"
            else
              "${hcCopy.ask} about browser page…"
            end
        ' <<<"$payload")

        ${
          if host.isDarwin
          then ''
            # Close all inherited pipe FDs so nixos-browser-host returns immediately
            # instead of waiting for DarwinShims to close.
            HEY_COMPUTER_ATTACH_FILE="''${ctx_file}"$'\n' \
              HEY_COMPUTER_PROMPT_PREFIX="$prompt_prefix" \
              nohup ${scripts.rofi-launch} ask </dev/null >/dev/null 2>&1 &
          ''
          else ''
            if instances=$(hyprctl instances -j 2>/dev/null); then
              IFS='|' read -r sig wl < <(jq -r \
                --arg sig "''${HYPRLAND_INSTANCE_SIGNATURE:-}" \
                --arg wl "''${WAYLAND_DISPLAY:-}" \
                '((map(select(.instance == $sig)) + map(select(.wl_socket == $wl)) + .)[0] // {}) | "\(.instance // "")|\(.wl_socket // "")"' \
                <<<"$instances" 2>/dev/null) || true
              [ -z "''${sig:-}" ] || export HYPRLAND_INSTANCE_SIGNATURE="$sig"
              [ -z "''${wl:-}" ] || export WAYLAND_DISPLAY="$wl"
            fi

            # Close all inherited pipe FDs so nixos-browser-host returns immediately
            # instead of waiting for Rofi to close.
            HEY_COMPUTER_ATTACH_FILE="''${ctx_file}"$'\n' \
              HEY_COMPUTER_PROMPT_PREFIX="$prompt_prefix" \
              nohup systemd-run --user --scope --quiet --collect \
                --setenv=WAYLAND_DISPLAY="''${WAYLAND_DISPLAY:-wayland-1}" \
                --setenv=HYPRLAND_INSTANCE_SIGNATURE="''${HYPRLAND_INSTANCE_SIGNATURE:-}" \
                -- ${scripts.rofi-launch} ask </dev/null >/dev/null 2>&1 &
          ''
        }

        printf '{"ok":true,"message":"Opened ${hcCopy.ask}"}\n'
      '';
  };
}
