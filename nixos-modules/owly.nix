{
  config,
  lib,
  pkgs,
  ...
}: let
  cfg = config.configured.owly;
  # The interfaces a session creates (packaging/90-owly-unmanaged.conf).
  ifaces = [
    "awdl0"
    "owlymon0"
    "owlyibss0"
    "owlyap0"
    "owlygo0"
  ];
  toml = pkgs.formats.toml {};
in {
  options.configured.owly = {
    enable = lib.mkEnableOption "Owly AirDrop radio daemon (owlyd) and CLI";

    package = lib.mkOption {
      type = lib.types.package;
      default = pkgs.owly;
      defaultText = lib.literalExpression "pkgs.owly";
      description = "The owly package to use.";
    };

    settings = lib.mkOption {
      inherit (toml) type;
      default = {};
      example = {
        allow_untested = true;
        country = "DE";
      };
      description = "/etc/owly/radio.toml: radio setup and channel selection overrides.";
    };

    drivers = lib.mkOption {
      inherit (toml) type;
      default = {};
      description = "Optional /etc/owly/drivers.toml overrides for driver quirks.";
    };

    openFirewall = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = "Open TCP 8771 (owly receive) and UDP 5353 (mDNS) on awdl0.";
    };
  };

  config = lib.mkIf cfg.enable {
    environment = {
      systemPackages = [cfg.package];
      etc = {
        "owly/radio.toml" = lib.mkIf (cfg.settings != {}) {
          source = toml.generate "radio.toml" cfg.settings;
        };
        "owly/drivers.toml" = lib.mkIf (cfg.drivers != {}) {
          source = toml.generate "drivers.toml" cfg.drivers;
        };
      };
    };

    security.polkit.enable = true;

    systemd = {
      # owlyd's unit (D-Bus activates it on the first call).
      packages = [cfg.package];

      # Tools owlyd invokes: nmcli matching the system NetworkManager daemon to
      # release/reconnect the station, ip/ping for shared-mode checks, mount for debugfs.
      services.owlyd.path = [
        config.networking.networkmanager.package
        pkgs.iproute2
        pkgs.iputils
        pkgs.util-linux
      ];

      # packaging/10-owly-awdl0.link: udev must not assign awdl0 a separate MAC (AWDL-2).
      network.links."10-owly-awdl0" = {
        matchConfig.OriginalName = "awdl0";
        linkConfig.MACAddressPolicy = "none";
      };
    };

    services = {
      # owlyd's D-Bus name, policy, and activation file.
      dbus.packages = [cfg.package];

      # Keep Avahi off AWDL/monitor interfaces so owly's own mDNS responder owns awdl0.
      avahi.settings.server.deny-interfaces = lib.mkIf config.services.avahi.enable ifaces;

      # Prevent NixOS's wpa_supplicant udev restart hook from firing on monitor VIF churn.
      udev.packages = [
        (pkgs.writeTextDir "lib/udev/rules.d/00-owly.rules" ''
          SUBSYSTEM=="net", KERNEL=="${lib.concatStringsSep "|" ifaces}", RUN:="${pkgs.coreutils}/bin/true"
        '')
      ];
    };

    networking = {
      networkmanager.unmanaged = map (i: "interface-name:${i}") ifaces;
      firewall.interfaces.awdl0 = lib.mkIf cfg.openFirewall {
        allowedTCPPorts = [8771];
        allowedUDPPorts = [5353];
      };
    };
  };
}
