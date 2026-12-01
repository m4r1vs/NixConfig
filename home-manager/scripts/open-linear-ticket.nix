{
  scripts,
  helpers,
  ...
}: {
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

      clipboard="$(${helpers.clipboard.paste} 2>/dev/null || true)"
      ticket="$(extract_ticket "$clipboard" || true)"

      if [[ -n "$ticket" ]]; then
        ${helpers.openUrl} "https://linear.app/meetovo/issue/$ticket"
        ${scripts.nixos-notify} "Opening $ticket in Linear"
      else
        preview="''${clipboard//$'\r'/}"
        preview="''${preview//$'\n'/ }"
        if [ "''${#preview}" -gt 80 ]; then
          preview="''${preview:0:77}..."
        fi
        ${scripts.nixos-notify} "Not a Ticket: $preview"
      fi
    '';
  };
}
