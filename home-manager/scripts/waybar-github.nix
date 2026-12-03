{
  pkgs,
  helpers,
  ...
}: {
  waybar-github = helpers.mkScript {
    name = "waybar-github";
    text = ''
      # Fetch notifications using gh CLI
      # Use --cache to avoid hitting rate limits too hard
      if ! notifications=$(${pkgs.gh}/bin/gh api notifications --cache 4m 2>/dev/null); then
        # If gh fails (e.g. not logged in), output nothing
        echo '{"text": " ", "tooltip": "Not logged into GitHub", "class": "error"}'
        exit 0
      fi

      # Unreadable output falls through to the "0" branch below
      count=$(echo "$notifications" | ${pkgs.jq}/bin/jq 'length' || true)

      if [ "$count" -gt 0 ]; then
        echo "{\"text\": \" $count\", \"tooltip\": \"$count unread notifications\", \"class\": \"unread\"}"
      else
        echo '{"text": " 0", "tooltip": "No unread notifications", "class": "read"}'
      fi
    '';
  };
}
