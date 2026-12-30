{
  pkgs,
  lib,
  host,
  config,
  systemArgs,
  helpers,
  scripts,
  ...
}: let
  gitlab =
    systemArgs.gitlab or {
      url = "https://gitlab.com";
      inherit (systemArgs) username;
    };
  hmCfg = config.home-manager.users.${systemArgs.username};
  patFile = hmCfg.programs.configured.mcp.gitlab.patFile;

  listRows = ''
    jq -r '
      ${helpers.heyComputerJq}
      ${helpers.rofiRowJq}
      .[] | rofi_row(.label; clean(.title); .project; .project; .url)
    ' "$MRS_JSON" 2>/dev/null || true
  '';

  rofiScript = helpers.mkScript {
    name = "rofi-gitlab-search";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.curl
      pkgs.jq
    ];
    text =
      # bash
      ''
        RUNTIME_DIR="''${XDG_RUNTIME_DIR:-/tmp}"
        MRS_JSON="$RUNTIME_DIR/rofi_gitlab_mrs.json"
        SEL_JSON="$RUNTIME_DIR/rofi_gitlab_selected.json"

        ${helpers.rofiRows}

        retv="''${ROFI_RETV:-0}"
        info="''${ROFI_INFO:-}"
        selection="''${1:-}"

        if [ $# -eq 0 ] && [ "$retv" -eq 0 ]; then
          # 1. Read GitLab Personal Access Token (shared with gitlab-mcp)
          PAT_FILE=${lib.escapeShellArg patFile}
          if [ ! -r "$PAT_FILE" ]; then
            ${scripts.nixos-notify} -u normal -n nix-mascot-panicked -e -t 5000 -h string:synchronous:rofi-gitlab-search \
              "GitLab MR search" "Missing PAT file: $PAT_FILE" || true
            exit 0
          fi
          TOKEN=$(tr -d '\r\n' <"$PAT_FILE")
          if [ -z "$TOKEN" ]; then
            exit 0
          fi
          # The token is passed to curl via a file descriptor, never on its command line
          auth_header() { printf 'PRIVATE-TOKEN: %s\n' "$TOKEN"; }
          URL="${gitlab.url}/api/v4"

          fetch_mrs() {
            local query="$1"
            local label="$2"
            local body=""
            body=$(curl -fsS --connect-timeout 3 --max-time 10 -H @<(auth_header) \
              "$URL/merge_requests?state=opened&scope=all&per_page=50&$query=${gitlab.username}" 2>/dev/null || true)
            if [ -n "$body" ]; then
              jq -c --arg label "$label" '
                if type == "array" then
                  .[] | {
                    id: .iid,
                    project_id: .project_id,
                    project_path: ((.references.full // "") | sub("![0-9]+$"; "")),
                    title: .title,
                    url: .web_url,
                    ref: .source_branch,
                    target_branch: .target_branch,
                    sha: .sha,
                    draft: (.draft // .work_in_progress // false),
                    author: (.author.username // ""),
                    label: $label,
                    project: ((.references.full // "!\(.iid)") | sub("^.*/"; "") | sub("^meetovo-"; ""))
                  }
                else
                  empty
                end
              ' <<<"$body" 2>/dev/null || true
            fi
          }

          {
            fetch_mrs "assignee_username" "assigned" &
            fetch_mrs "reviewer_username" "review" &
            wait || true
          } | jq -s 'unique_by(.url)' >"$MRS_JSON" 2>/dev/null || printf '[]\n' >"$MRS_JSON"

          # Print to rofi
          ${listRows}
          exit 0
        fi

        # Allow direct invocation without ROFI_RETV when testing with an argument
        if [ -z "''${ROFI_RETV:-}" ] && [ $# -gt 0 ]; then
          retv=1
        fi

        if [ "$retv" -ne 1 ]; then
          exit 0
        fi

        case "$info" in
          action:*)
            # 4. Handle Action
            if [ ! -s "$SEL_JSON" ]; then
              exit 0
            fi

            MR_URL=$(jq -r '.url // empty' "$SEL_JSON" 2>/dev/null || true)
            MR_REF=$(jq -r '.ref // empty' "$SEL_JSON" 2>/dev/null || true)

            case "$info" in
              action:open)
                if [ -n "$MR_URL" ]; then
                  nohup ${helpers.openUrl} "$MR_URL" </dev/null >/dev/null 2>&1 &
                fi
                ;;
              action:copy-url)
                if [ -n "$MR_URL" ]; then
                  printf '%s' "$MR_URL" | ${helpers.clipboard.copy}
                  ${scripts.nixos-notify} -n nix-mascot-with-clipboard "Copied URL" "$MR_URL" || true
                fi
                ;;
              action:copy-branch)
                if [ -n "$MR_REF" ]; then
                  printf '%s' "$MR_REF" | ${helpers.clipboard.copy}
                  ${scripts.nixos-notify} -n nix-mascot-with-clipboard "Copied Branch" "$MR_REF" || true
                fi
                ;;
            esac
            exit 0
            ;;
          *)
            # 3. An MR was selected (backward compatible when ROFI_INFO is an MR URL)
            if [ ! -s "$MRS_JSON" ]; then
              exit 0
            fi

            if [ -n "$info" ]; then
              url=$(printf '%s' "$info" | tr -d '\n\r')
              jq -c --arg url "$url" 'first(.[] | select(.url == $url)) // empty' "$MRS_JSON" >"$SEL_JSON" 2>/dev/null || : >"$SEL_JSON"
            else
              jq -c --arg txt "$selection" 'first(.[] | select(.title == $txt)) // empty' "$MRS_JSON" >"$SEL_JSON" 2>/dev/null || : >"$SEL_JSON"
            fi

            if [ -s "$SEL_JSON" ]; then
              rofi_row open "Open in GitLab" "" info action:open
              rofi_row link "Copy URL" "" info action:copy-url
              rofi_row branch "Copy Branch" "" info action:copy-branch
            fi
            exit 0
            ;;
        esac
      '';
  };
in
  # Only macOS. Linux has pkgs/menus
  lib.optionalAttrs host.isDarwin {
    rofi-gitlab-search = rofiScript;
  }
