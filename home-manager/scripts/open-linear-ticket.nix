{
  lib,
  config,
  systemArgs,
  scripts,
  helpers,
  host,
  ...
}: let
  hasHeyComputer =
    (!host.isDarwin)
    && (config.home-manager.users.${systemArgs.username}.programs.configured.hey-computer.enable or false);
  heyComputer = lib.getExe config.home-manager.users.${systemArgs.username}.programs.hey-computer.package;
in {
  open-linear-ticket = helpers.mkScript {
    name = "open-linear-ticket";
    text = ''
      extract_ticket() {
        local LC_ALL=C
        local text="$1"
        local re='(^|[^A-Za-z0-9])([A-Z]{2,10}-[0-9]+)([^A-Za-z0-9]|$)'

        if [[ "$text" =~ $re ]]; then
          printf '%s\n' "''${BASH_REMATCH[2]}"
          return 0
        fi

        shopt -s nocasematch
        if [[ "$text" =~ $re ]]; then
          printf '%s\n' "''${BASH_REMATCH[2]^^}"
          shopt -u nocasematch
          return 0
        fi
        shopt -u nocasematch

        return 1
      }

      source_text="''${1:-}"
      if [[ -z "$source_text" ]]; then
        source_text="$(${helpers.clipboard.paste} 2>/dev/null || true)"
      fi
      ticket="$(extract_ticket "$source_text" || true)"

      if [[ -n "$ticket" ]]; then
        ${helpers.openUrl} "https://linear.app/meetovo/issue/$ticket"
        ${
        if hasHeyComputer
        then ''
          (
            response="$(${scripts.nixos-notify} -u low -i ${../../assets/nix-flake/with-notebook.png} -e -t 8000 -h string:synchronous:open-linear-ticket --action="brief=Brief in Computer" "Opening $ticket in Linear" || true)"
            if [[ "$response" == "brief" ]]; then
              ${heyComputer} ask --new -- "Brief me on Linear issue $ticket: fetch the issue details, assignee, and status, any linked GitLab MRs (status, pipeline, review comments), and any recent Slack mentions of $ticket into a concise, actionable brief." >/dev/null 2>&1 || true
              ${helpers.wakeHeyComputerWatcher}
            fi
          ) </dev/null >/dev/null 2>&1 &
        ''
        else ''
          ${scripts.nixos-notify} -i ${../../assets/nix-flake/with-notebook.png} "Opening $ticket in Linear"
        ''
      }
      else
        preview="''${source_text//$'\r'/}"
        preview="''${preview//$'\n'/ }"
        if [ "''${#preview}" -gt 80 ]; then
          preview="''${preview:0:77}..."
        fi
        ${scripts.nixos-notify} -i ${../../assets/nix-flake/panicked.png} "Not a Ticket: $preview"
      fi
    '';
  };
}
