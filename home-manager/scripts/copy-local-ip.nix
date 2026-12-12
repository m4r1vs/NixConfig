{
  pkgs,
  lib,
  helpers,
  host,
  scripts,
  ...
}: {
  copy-local-ip = helpers.mkScript {
    name = "copy-local-ip";
    runtimeInputs = [pkgs.gawk] ++ lib.optional (!host.isDarwin) pkgs.iproute2;
    text = ''
      # Source address of the default route, i.e. the IP of the active interface
      ${
        if host.isDarwin
        then ''
          IFACE=$(/sbin/route -n get 1.1.1.1 2>/dev/null | awk '/interface:/ { print $2; exit }' || true)
          IP=""
          if [ -n "$IFACE" ]; then
            IP=$(/usr/sbin/ipconfig getifaddr "$IFACE" 2>/dev/null || true)
          fi
        ''
        else ''
          IP="$(ip -4 route get 1.1.1.1 2>/dev/null | awk '{ for (i = 1; i < NF; i++) if ($i == "src") { print $(i + 1); exit } }' || true)"
        ''
      }

      if [ -z "$IP" ]; then
        ${scripts.nixos-notify} -u low -i ${../../assets/nix-flake/with-antenna.png} -e -t 3000 -h string:synchronous:copy-local-ip "No local IP" "Not connected to a network"
        exit 1
      fi

      printf '%s' "$IP" | ${helpers.clipboard.copy}
      ${helpers.playSound "clipboard"}
      ${scripts.nixos-notify} -u low -i ${../../assets/nix-flake/with-clipboard.png} -e -t 10000 -h string:synchronous:copy-local-ip "Copied IP:" "$IP"
    '';
  };
}
