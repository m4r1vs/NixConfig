{
  pkgs,
  scripts,
  helpers,
  ...
}: {
  caffeinate = helpers.mkScript {
    name = "caffeinate";
    runtimeInputs = [pkgs.coreutils];
    text = ''
      # Waybar's custom/caffeinate module refreshes on SIGRTMIN+8
      refresh_waybar() {
          ${helpers.waybarSignal "RTMIN+8"}
      }

      list_inhibitors() {
          ${pkgs.systemd}/bin/busctl call org.freedesktop.login1 /org/freedesktop/login1 org.freedesktop.login1.Manager ListInhibitors --json=short
      }

      if [ "''${1-}" = "toggle" ]; then
          if ${pkgs.procps}/bin/pgrep -f "systemd-inhibit --who=Nixos-Caffeinate" > /dev/null; then
              ${pkgs.procps}/bin/pkill -f "systemd-inhibit --who=Nixos-Caffeinate" || true
              # logind releases the lock asynchronously once the fd is closed
              sleep 0.1
              refresh_waybar
              ${scripts.nixos-notify} -u low -i ${../../assets/nix-flake/sleepy.png} -e -t 3500 -h string:synchronous:caffeinate-script "Uncaffeinated" "Now I can fall asleep 󰒲 "
          else
              # Signal waybar from inside the inhibited command, so the lock already exists
              ${pkgs.systemd}/bin/systemd-inhibit --who=Nixos-Caffeinate --why="Caffeinate active" --what=idle:sleep:handle-lid-switch \
                  ${pkgs.bash}/bin/sh -c "${helpers.waybarSignal "RTMIN+8"}; exec ${pkgs.coreutils}/bin/sleep infinity" &
              ${scripts.nixos-notify} -u low -i ${../../assets/nix-flake/caffeinated.png} -e -t 3500 -h string:synchronous:caffeinate-script "Caffeinated" "No more falling asleep!!"
          fi
      else
          # The exit status stays jq's, as it was before pipefail
          { list_inhibitors || true; } | ${pkgs.jq}/bin/jq -c '.data[0] as $i |
              if any($i[]; .[1] == "Nixos-Caffeinate") then {
                  text: "󰅶",
                  class: "active",
                  tooltip: ($i | map(select(.[3] == "block")) |
                      if length > 0 then
                          "<b>Active Inhibitors:</b>\n" + (map("• <b>\(.[1])</b> (\(.[0])): \(.[2])") | join("\n"))
                      else
                          "No active inhibitors"
                      end)
              } else {
                  text: "",
                  class: "inactive"
              } end'
      fi
    '';
  };
}
