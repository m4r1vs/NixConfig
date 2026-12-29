{
  description = "Marius' Nixos Configuration Flake";

  inputs = {
    nixpkgs.url = "github:nixos/nixpkgs?ref=nixos-26.11";
    nixpkgs_master.url = "github:nixos/nixpkgs?ref=master";
    nixos-wsl = {
      # Run NixOS on Windows Subsystem for Linux
      url = "github:nix-community/NixOS-WSL/main";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    nix-darwin = {
      # Use this config to configure MacOS hosts
      url = "github:nix-darwin/nix-darwin?ref=nix-darwin-26.11";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    comin = {
      # GitOps
      url = "github:m4r1vs/comin";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    keypress-visualizer = {
      # Show keypresses
      url = "github:m4r1vs/keypress-visualizer-rust";
      inputs.nixpkgs.follows = "nixpkgs";
      inputs.rust-overlay.follows = "rust-overlay";
    };
    hunk = {
      # Diff Viewer in Terminal
      url = "github:modem-dev/hunk";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    m3-expressive = {
      # Material Design 3 / M3 Expressive agent skill (tokens, component specs, visuals)
      url = "github:abhixv/google-m3-expressive-design-skill";
      flake = false;
    };
    gitlab-mcp = {
      # GitLab MCP server (built via importNpmLock; upstream flake's npmDepsHash is stale)
      url = "github:zereight/gitlab-mcp";
      flake = false;
    };
    hyprland-which-key = {
      # Show Hyprland keyboard shortcuts
      url = "gitlab:m4r1vs/hyprland-which-key?ref=master";
      inputs.nixpkgs.follows = "nixpkgs";
      inputs.rust-overlay.follows = "rust-overlay";
    };
    hyprland-macos-zoom = {
      # macOS-like ctrl+scroll screen zoom (Hyprland plugin)
      url = "github:m4r1vs/hyprland-macos-zoom";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    golazo = {
      # Soccer score viewer
      url = "github:m4r1vs/golazo?ref=main";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    spotify-player = {
      # Fork: custom title, playlist page, podcasts in library
      url = "github:m4r1vs/spotify-player?ref=master";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    helium = {
      # Helium web browser
      url = "github:oxcl/nix-flake-helium-browser";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    zen-browser = {
      # Zen web browser + Home Manager module
      url = "github:0xc000022070/zen-browser-flake";
      inputs.nixpkgs.follows = "nixpkgs";
      inputs.home-manager.follows = "home-manager";
    };
    browser-extension = {
      # General-purpose NixOS Integration browser extension (Firefox/Zen + Chromium/Helium)
      url = "github:m4r1vs/NixConfig-Browser-Extension";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    home-manager = {
      # Configure programs using nix
      url = "github:nix-community/home-manager?ref=release-26.11";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    disko = {
      # Declare how disks are formatted and partitioned
      url = "github:nix-community/disko";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    nix-index-database = {
      # Find files exported by packages in nixpkgs
      url = "github:nix-community/nix-index-database";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    nix-amd-ai = {
      # XRT + amdxdna shim + FastFlowLM for the Ryzen AI NPU (worknix).
      # Deliberately NOT following our nixpkgs: the packages are built against
      # its own pin and served from nix-amd-ai.cachix.org; following would
      # rebuild XRT and friends from source.
      url = "github:noamsto/nix-amd-ai";
      # Its nix-darwin only feeds its own darwin-module check; share ours
      # instead of locking a second copy.
      inputs.nix-darwin.follows = "nix-darwin";
    };
    npu-dictate = {
      # Push-to-talk & wakeword dictation; needs configured.npu.server.enable
      # (worknix) or configured.whisperStt.enable (desknix).
      # Deliberately NOT following our nixpkgs: its live recogniser links
      # sherpa-onnx, and the flake pins the nixpkgs whose sherpa-onnx matches
      # the crate it builds with. Following would fail its version assertion.
      url = "gitlab:m4r1vs/npu-dictate?ref=master";
      inputs.rust-overlay.follows = "rust-overlay";
    };
    hey-computer = {
      # Assistant harness: central server + host nodes on a warm agy agent. On
      # Linux it builds with rust-lang's toolchain from the rust-overlay it pins
      # itself; home-manager is only used by its checks. Its obsidian-skills
      # input stays pinned by the flake on purpose.
      url = "github:m4r1vs/hey-computer";
      inputs.nixpkgs.follows = "nixpkgs";
      inputs.home-manager.follows = "home-manager";
    };
    niks3 = {
      # Nix cache on nixner. CI runs the client of the same version, see
      # .github/workflows/build-host.yml.
      # Deliberately NOT following our nixpkgs: it needs a newer Go.
      url = "github:Mic92/niks3/v1.19.0";
      inputs.treefmt-nix.follows = "";
    };
    agenix = {
      # Age-encrypted secrets decrypted to /run/agenix at activation time
      url = "github:ryantm/agenix";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    dark-yazi = {
      # Yazi flavor (dark)
      url = "github:m4r1vs/dark.yazi";
      flake = false;
    };
    light-yazi = {
      # Yazi flavor (light)
      url = "github:m4r1vs/light.yazi";
      flake = false;
    };
    rust-overlay = {
      # Shared by our Rust flake inputs, except hey-computer
      url = "github:oxalica/rust-overlay";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    pre-commit-hooks = {
      url = "github:cachix/git-hooks.nix";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    marius-wayland-shell = {
      # Our own shell for Hyprland, which takes over from rofi menu by menu. Its
      # home-manager is only used by its checks.
      url = "github:m4r1vs/marius-wayland-shell";
      inputs.nixpkgs.follows = "nixpkgs";
      inputs.home-manager.follows = "home-manager";
    };
    darwin-shims = {
      # The macOS app behind rofi and the menu bar items, plus small native tools
      url = "github:m4r1vs/DarwinShims";
      inputs.nixpkgs.follows = "nixpkgs";
    };
  };

  nixConfig = {
    extra-substituters = [
      "https://nix-community.cachix.org" # Community cache
    ];
    extra-trusted-substituters = [
      "https://nix-community.cachix.org" # Community cache
    ];
    extra-trusted-public-keys = [
      "nix-community.cachix.org-1:mB9FSh9qf2dCimDSUo8Zy7bkq5CX+/rkCWyvRCYg3Fs="
    ];
  };

  outputs = {self, ...} @ inputs: let
    systems = ["x86_64-linux" "aarch64-linux" "aarch64-darwin"];
    forAllSystems = inputs.nixpkgs.lib.genAttrs systems;
    globalArgs = {
      username = "mn";
      git = {
        name = "Marius Niveri";
        email = "marius.niveri@gmail.com";
      };
      useWorkProfileByDefault = false;
      obsidianVault = "Marius' Remote Vault";
    };
    makeTheme = import ./makeTheme.nix;
    commonModules = [
      ./hosts
      ./nixpkgs.nix
    ];
    # keypress-visualizer must be imported on every NixOS host (exactly once),
    # since nixos-modules/desktop.nix defines its option.
    nixosModules =
      [
        inputs.agenix.nixosModules.default
        inputs.keypress-visualizer.nixosModules.default
      ]
      ++ commonModules;
    /*
    Builds a NixOS workstation from this configuration. Hosts that live in
    another repository and have this flake as an input are built with it, so
    its arguments are a public interface (see CLAUDE.md).
    */
    mkHost = {
      hostname,
      username,
      git,
      # Colour names from makeTheme.nix: {primary, secondary}
      theme,
      obsidianVault ? null,
      system ? "x86_64-linux",
      modules ? [],
      # Further module arguments, such as the flake inputs of the calling flake
      extraArgs ? {},
    }: let
      systemArgs =
        {
          inherit username git system hostname;
          useWorkProfileByDefault = false;
          theme = makeTheme theme;
        }
        // inputs.nixpkgs.lib.optionalAttrs (obsidianVault != null) {
          inherit obsidianVault;
        };
    in
      inputs.nixpkgs.lib.nixosSystem {
        inherit system;
        modules =
          modules
          ++ [
            ./hosts/nixos.nix

            inputs.disko.nixosModules.disko
            inputs.nix-index-database.nixosModules.nix-index
            inputs.home-manager.nixosModules.home-manager

            {config._module.args = {inherit systemArgs self inputs;} // extraArgs;}
          ]
          ++ nixosModules;
      };
  in {
    lib = {inherit mkHost;};
    nixosConfigurations =
      {
        worknix = inputs.nixpkgs.lib.nixosSystem (let
          systemArgs = {
            username = "mn";
            git = {
              name = "Marius Niveri";
              email = "marius@meetovo.de";
            };
            useWorkProfileByDefault = true;
            obsidianVault = "Marius' Remote Vault";
            gitlab = {
              url = "https://gitlab.tools.meetovo.dev";
              username = "m4r1vs";
            };
            system = "x86_64-linux";
            theme = makeTheme {
              primary = "purple";
              secondary = "magenta";
            };
            hostname = "worknix";
          };
        in {
          inherit (systemArgs) system;
          modules =
            [
              ./hosts/worknix
              ./hosts/nixos.nix

              inputs.disko.nixosModules.disko
              inputs.nix-index-database.nixosModules.nix-index
              inputs.home-manager.nixosModules.home-manager
              inputs.nix-amd-ai.nixosModules.default

              {config._module.args = {inherit systemArgs self inputs;};}
            ]
            ++ nixosModules;
        });
        nixpad = inputs.nixpkgs.lib.nixosSystem (let
          systemArgs =
            globalArgs
            // {
              system = "x86_64-linux";
              theme = makeTheme {
                primary = "purple";
                secondary = "magenta";
              };
              hostname = "nixpad";
            };
        in {
          inherit (systemArgs) system;
          modules =
            [
              ./hosts/nixpad
              ./hosts/nixos.nix

              inputs.disko.nixosModules.disko
              inputs.nix-index-database.nixosModules.nix-index
              inputs.home-manager.nixosModules.home-manager

              {config._module.args = {inherit systemArgs self inputs;};}
            ]
            ++ nixosModules;
        });
        virtnix = inputs.nixpkgs.lib.nixosSystem (let
          systemArgs =
            globalArgs
            // {
              system = "aarch64-linux";
              theme = makeTheme {
                primary = "green";
                secondary = "orange";
              };
              hostname = "virtnix";
            };
        in {
          inherit (systemArgs) system;
          modules =
            [
              ./hosts/virtnix
              ./hosts/nixos.nix

              inputs.disko.nixosModules.disko
              inputs.nix-index-database.nixosModules.nix-index
              inputs.home-manager.nixosModules.home-manager

              {config._module.args = {inherit systemArgs self inputs;};}
            ]
            ++ nixosModules;
        });
        nixner = inputs.nixpkgs.lib.nixosSystem (let
          systemArgs =
            globalArgs
            // {
              system = "x86_64-linux";
              theme = makeTheme {
                primary = "orange";
                secondary = "green";
              };
              ipv4 = "35.210.234.143";
              hostname = "nixner";
              domain = "niveri.dev";
            };
        in {
          inherit (systemArgs) system;
          modules =
            [
              ./hosts/nixner
              ./hosts/nixos.nix

              inputs.comin.nixosModules.comin
              inputs.disko.nixosModules.disko
              inputs.niks3.nixosModules.niks3
              inputs.nix-index-database.nixosModules.nix-index
              inputs.home-manager.nixosModules.home-manager

              {config._module.args = {inherit systemArgs self inputs;};}
            ]
            ++ nixosModules;
        });
        brainix = inputs.nixpkgs.lib.nixosSystem (let
          systemArgs =
            globalArgs
            // {
              system = "x86_64-linux";
              theme = makeTheme {
                primary = "cyan";
                secondary = "purple";
              };
              ipv4 = "35.210.98.131";
              hostname = "brainix";
              domain = "niveri.dev";
            };
        in {
          inherit (systemArgs) system;
          modules =
            [
              ./hosts/brainix
              ./hosts/nixos.nix

              inputs.comin.nixosModules.comin
              inputs.disko.nixosModules.disko
              inputs.hey-computer.nixosModules.server
              inputs.nix-index-database.nixosModules.nix-index
              inputs.home-manager.nixosModules.home-manager

              {config._module.args = {inherit systemArgs self inputs;};}
            ]
            ++ nixosModules;
        });
        desknix = inputs.nixpkgs.lib.nixosSystem (let
          systemArgs =
            globalArgs
            // {
              system = "x86_64-linux";
              theme = makeTheme {
                primary = "green";
                secondary = "orange";
              };
              hostname = "desknix";
            };
        in {
          inherit (systemArgs) system;
          modules =
            [
              ./hosts/desknix
              ./hosts/nixos.nix

              inputs.disko.nixosModules.disko
              inputs.nix-index-database.nixosModules.nix-index
              inputs.home-manager.nixosModules.home-manager

              {config._module.args = {inherit systemArgs self inputs;};}
            ]
            ++ nixosModules;
        });
        winix = inputs.nixpkgs.lib.nixosSystem (let
          systemArgs =
            globalArgs
            // {
              system = "x86_64-linux";
              theme = makeTheme {
                primary = "green";
                secondary = "orange";
              };
              hostname = "winix";
            };
        in {
          inherit (systemArgs) system;
          modules =
            [
              ./hosts/winix
              ./hosts/nixos.nix

              inputs.nixos-wsl.nixosModules.default
              inputs.nix-index-database.nixosModules.nix-index
              inputs.home-manager.nixosModules.home-manager

              {config._module.args = {inherit systemArgs self inputs;};}
            ]
            ++ nixosModules;
        });
        bootstrap_local_x86_64 = inputs.nixpkgs.lib.nixosSystem (let
          systemArgs =
            globalArgs
            // {
              username = "nixos";
              system = "x86_64-linux";
              theme = makeTheme {
                primary = "green";
                secondary = "orange";
              };
              hostname = "nixiso";
            };
        in {
          inherit (systemArgs) system;
          modules =
            [
              ./bootstrap/local.nix
              ./hosts/nixos.nix

              inputs.home-manager.nixosModules.home-manager
              inputs.nix-index-database.nixosModules.nix-index

              {config._module.args = {inherit systemArgs self inputs;};}
              {services.getty.autologinUser = systemArgs.username;}
            ]
            ++ nixosModules;
        });
        bootstrap_remote_arm64 = inputs.nixpkgs.lib.nixosSystem (let
          systemArgs =
            globalArgs
            // {
              username = "nixos";
              system = "aarch64-linux";
              theme = makeTheme {
                primary = "green";
                secondary = "orange";
              };
              hostname = "nixiso_remote_arm";
            };
        in {
          inherit (systemArgs) system;
          modules =
            [
              ./bootstrap/remote.nix
              ./hosts/nixos.nix

              inputs.home-manager.nixosModules.home-manager
              inputs.nix-index-database.nixosModules.nix-index

              {config._module.args = {inherit systemArgs self inputs;};}
            ]
            ++ nixosModules;
        });
      }
      // (import ./hosts/kubenix) {
        inherit inputs globalArgs self makeTheme;
        modules =
          [
            ./hosts/nixos.nix

            inputs.comin.nixosModules.comin
            inputs.disko.nixosModules.disko
            inputs.nix-index-database.nixosModules.nix-index
            inputs.home-manager.nixosModules.home-manager
          ]
          ++ nixosModules;
      };
    darwinConfigurations = {
      nixbook = inputs.nix-darwin.lib.darwinSystem (let
        systemArgs =
          globalArgs
          // {
            gitlab = {
              url = "https://gitlab.tools.meetovo.dev";
              username = "m4r1vs";
            };
            system = "aarch64-darwin";
            theme = makeTheme {
              primary = "green";
              secondary = "orange";
            };
            hostname = "nixbook";
          };
      in {
        inherit (systemArgs) system;
        modules =
          [
            ./hosts/darwin
            ./hosts/darwin/nixbook

            inputs.agenix.darwinModules.default
            inputs.nix-index-database.darwinModules.nix-index
            inputs.home-manager.darwinModules.home-manager
            {config._module.args = {inherit systemArgs self inputs;};}
          ]
          ++ commonModules;
      });
    };
    packages = let
      # The Android app whose links open for brainix' dashboard. `android-install` of the
      # hey-computer flake signs this APK for an install by adb.
      hey-computer-android = system:
        inputs.hey-computer.lib.mkAndroidRelease {
          inherit system;
          appLinkHost = self.nixosConfigurations.brainix.config.services.hey-computer.nginx.dashboardDomain;
        };
    in {
      x86_64-linux.hey-computer-android = hey-computer-android "x86_64-linux";
      aarch64-darwin.hey-computer-android = hey-computer-android "aarch64-darwin";
      x86_64-linux.bootstrap_local_x86_64 = self.nixosConfigurations.bootstrap_local_x86_64.config.system.build.images.iso-installer;
      aarch64-linux.bootstrap_remote_arm64 = self.nixosConfigurations.bootstrap_remote_arm64.config.system.build.images.iso-installer;
    };
    checks = forAllSystems (system: let
      inherit (inputs.nixpkgs) lib;
      isoHosts = ["bootstrap_local_x86_64" "bootstrap_remote_arm64"];
      # Called the way another repository's flake calls it, with this flake as its input
      downstreamExample = ((import ./examples/downstream/flake.nix).outputs {upstream = self;}).nixosConfigurations;
      # Evaluate (not build) every host of this system, so a host that stops
      # evaluating fails `nix flake check` instead of going unnoticed.
      hostDrvPath = name: host:
        builtins.unsafeDiscardStringContext (
          if builtins.elem name isoHosts
          then host.config.system.build.images.iso-installer.drvPath
          else host.config.system.build.toplevel.drvPath
        );
      hosts =
        lib.filterAttrs
        (_: host: host.pkgs.stdenv.hostPlatform.system == system)
        (self.nixosConfigurations // self.darwinConfigurations // downstreamExample);
    in {
      pre-commit-check = inputs.pre-commit-hooks.lib.${system}.run {
        src = ./.;
        hooks = {
          alejandra.enable = true;
          statix.enable = true;
          deadnix.enable = true;
        };
      };
      eval-hosts =
        inputs.nixpkgs.legacyPackages.${system}.writeText "eval-hosts"
        (lib.concatLines (lib.mapAttrsToList hostDrvPath hosts));
    });
    devShells = forAllSystems (system: {
      default = inputs.nixpkgs.legacyPackages.${system}.mkShell {
        inherit (self.checks.${system}.pre-commit-check) shellHook;
        buildInputs =
          self.checks.${system}.pre-commit-check.enabledPackages
          ++ [
            inputs.nixpkgs.legacyPackages.${system}.google-cloud-sdk
            inputs.nixpkgs.legacyPackages.${system}.wrangler
          ];
        # Cloudflare's CLI reports usage by default
        WRANGLER_SEND_METRICS = "false";
      };
    });
  };
}
