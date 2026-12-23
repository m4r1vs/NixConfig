{
  pkgs,
  systemArgs,
  lib,
  config,
  ...
}:
with lib; let
  isDarwin = systemArgs.system == "aarch64-darwin";
  inherit (config.configured) host;
in {
  imports = [
    ./host.nix
    ../home-manager
  ];

  configured = {
    home-manager.enable = true;
  };

  services = {
    openssh.enable = true;
  };

  nix =
    {
      settings = {
        experimental-features = ["nix-command" "flakes"];
        accept-flake-config = true;
        trusted-users = [
          "@wheel"
          "@admin"
        ];
        # trusted-substituters only allowlists caches; this list is what gets queried.
        # TODO: add https://nix-cache.niveri.dev once configured.server.services.cache is re-enabled on nixner.
        substituters = [
          "https://nix-community.cachix.org"
        ];
        trusted-substituters = [
          "https://nix-community.cachix.org"
          "https://nix-cache.niveri.dev"
        ];
        trusted-public-keys = [
          "nix-community.cachix.org-1:mB9FSh9qf2dCimDSUo8Zy7bkq5CX+/rkCWyvRCYg3Fs="
          "nix-cache.niveri.dev:jg3SW6BDJ0sNlPxVu7VzXo3IYa3jKNUutfbYpcKSOB8="
        ];
      };
    }
    // (
      if isDarwin
      then {
        gc = {
          automatic = true;
          interval = {
            Hour = 3;
            Minute = 15;
            Weekday = 7;
          };
          options = "--delete-older-than 10d";
        };
        optimise = {
          automatic = true;
          interval = {
            Hour = 3;
            Minute = 15;
            Weekday = 0;
          };
        };
      }
      # NixOS: garbage collection is done by nh clean (hosts/nixos.nix)
      else {
        optimise.automatic = true;
      }
    );

  programs = {
    zsh.enable = true;
    gnupg.agent = {
      enable = true;
      enableSSHSupport = true;
    };
  };

  environment = {
    systemPackages = with pkgs;
      [
        curl
        htop-vim
        jq
        ripgrep
        unzip
        wget
      ]
      ++ optionals host.isGraphical [
        exiftool
        ffmpeg
        imagemagick
      ];
  };

  # Headless hosts (servers, ISOs, WSL) have no use for fonts
  fonts = with pkgs;
    mkIf host.isGraphical ({
        packages =
          [
            eb-garamond
            fcsp-fonts
            inter-nerdfont
            nerd-fonts.departure-mono
            nerd-fonts.go-mono
            nerd-fonts.jetbrains-mono
            open-sans
            public-sans
            reforma-fonts
            ubuntu-classic
          ]
          ++ optionals (!isDarwin) [
            apple-color-emoji
            hey-computer-icons
            samsung-clock-font
            sf-pro-nerd-font
          ];
      }
      // optionalAttrs (!isDarwin) {
        enableDefaultPackages = true;
        fontconfig = {
          defaultFonts = {
            serif = ["Reforma 1969"];
            sansSerif = ["Reforma 2018"];
            monospace = ["JetBrainsMono Nerd Font Propo"];
            emoji = ["Apple Color Emoji"];
          };
          # NixOS's defaultFonts has no system-ui key; keep UI chrome on SF Pro
          # instead of falling back to Reforma 2018 via sans-serif.
          localConf = ''
            <?xml version="1.0"?>
            <!DOCTYPE fontconfig SYSTEM "urn:fontconfig:fonts.dtd">
            <fontconfig>
              <alias binding="same">
                <family>system-ui</family>
                <prefer>
                  <family>SFProDisplay Nerd Font</family>
                </prefer>
              </alias>
            </fontconfig>
          '';
        };
        fontDir.enable = true;
      });
}
