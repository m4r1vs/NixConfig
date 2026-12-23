{
  helpers,
  host,
  lib,
  pkgs,
  scripts,
  ...
}:
lib.optionalAttrs host.isDarwin {
  toggle-hdr-reference-mode = helpers.mkScript {
    name = "toggle-hdr-reference-mode";
    text =
      # bash
      ''
        default_preset="Apple XDR Display (P3-1600 nits)"
        hdr_preset="HDR Video (P3-ST 2084)"

        if ! result=$(${pkgs.darwin-shims}/bin/darwin-shims toggle-display-preset "$default_preset" "$hdr_preset" 2>&1); then
          ${scripts.nixos-notify} -u normal -n nix-mascot-panicked -e -t 5000 -h string:synchronous:toggle-hdr-reference-mode \
            "Failed to Toggle Reference Mode" "$result"
          exit 1
        fi

        if [ "$result" = "$hdr_preset" ]; then
          ${scripts.nixos-notify} -u low -n nix-mascot-with-monitor -e -t 4000 -h string:synchronous:toggle-hdr-reference-mode \
            "HDR Reference Mode" "$result"
        else
          ${scripts.nixos-notify} -u low -n nix-mascot-with-monitor -e -t 4000 -h string:synchronous:toggle-hdr-reference-mode \
            "Default XDR Mode" "$result"
        fi
      '';
  };
}
