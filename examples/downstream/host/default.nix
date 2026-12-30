/*
Stand-in for the hosts that consume this flake from their own repository (see
"Downstream hosts" in CLAUDE.md). It sets everything those hosts rely on, so
the eval-hosts check fails here when a change would break them.
*/
{
  config,
  lib,
  ownInputs,
  pkgs,
  systemArgs,
  ...
}: {
  # Placeholder disks: enough to evaluate, never installed
  fileSystems = {
    "/" = {
      device = "/dev/disk/by-label/nixos";
      fsType = "btrfs";
    };
    "/boot" = {
      device = "/dev/disk/by-label/boot";
      fsType = "vfat";
    };
  };
  boot.initrd.luks.devices.cryptroot.device = "/dev/disk/by-partlabel/luks";

  # The repository this host is built from; auto-upgrade builds it as root
  services.configured.auto-upgrade.flake = "github:example-owner/example-nixos-config";

  assertions = [
    {
      assertion = ownInputs ? upstream;
      message = "mkHost no longer passes extraArgs on to the modules.";
    }
    # Like yannix, this host only sets Helium, so Zen must not reach it
    {
      assertion = let
        home = config.home-manager.users.${systemArgs.username};
      in
        !home.programs.zen-browser.enable
        && !lib.hasInfix "Zen" (builtins.toJSON home.programs.waybar.settings);
      message = "Zen reaches a host that only uses Helium.";
    }
  ];

  configured = {
    host.isDev = false;
    nvidia.enable = false;
    desktop = {
      enable = true;
      windowManagers = {
        hyprland.enable = true;
      };
    };
    limine = {
      memtest = true;
      secureboot = true;
    };
    # Placeholders; real values are read on the machine (TPM_HARDENINGS.md)
    tpmUnlock = {
      volumeKeyId = "0000000000000000000000000000000000000000000000000000000000000000";
      resumeOffset = 0;
    };
    laptop = {
      enable = true;
      chargeLimit = 80;
    };
  };

  programs = {
    _1password.enable = false;
    _1password-gui.enable = false;
  };

  home-manager.users.${systemArgs.username} = {
    programs.configured = {
      browser = {
        default = "helium";
        secondaryProfile = false;
      };
      hyprland = {
        # One app placed when it starts, one kept on its workspace by a rule
        startupApps = [
          {
            command = "true";
            workspace = "name:0-obsidian";
          }
          {
            command = "true";
            workspace = 2;
            match.initial_class = "^(example)$";
          }
        ];
        umlautBinds = false;
        maxVolume = 150;
        powerMenuExit = true;
      };
      hyprlock.scaling = 2.0;
      wayland-shell.enable = true;
      # Does nothing on Linux any more, but can still be set
      rofi.enable = true;
    };

    wayland.windowManager.hyprland.settings = {
      config.input.kb_layout = lib.mkForce "de,us";
      monitor = lib.mkForce [
        {
          output = "";
          mode = "highres";
          position = "auto";
          scale = 2;
        }
      ];
      bind = [
        {
          _args = [
            "SUPER + code:49"
            (lib.generators.mkLuaInline ''hl.dsp.focus({ workspace = "name:0-obsidian" })'')
            {description = "Switch to workspace 0";}
          ];
        }
      ];
      workspace_rule = [
        {
          workspace = "name:0-obsidian";
          persistent = true;
        }
      ];
      window_rule = lib.mkAfter [
        {
          match.initial_class = "^(md.obsidian.Obsidian)$";
          workspace = "name:0-obsidian";
        }
      ];
      on = [
        {
          _args = [
            "hyprland.start"
            (lib.generators.mkLuaInline ''
              function()
                hl.exec_cmd("true")
              end'')
          ];
        }
      ];
    };

    services.configured.auto-upgrade.schedule = "weekly";

    programs = {
      waybar.settings.mainBar."hyprland/workspaces".format = "{name}";
      # A menu of its own, from a script that asks with `wayland-shell pick`
      wayland-shell.menus.example.run = [
        "${pkgs.writeShellApplication {
          name = "example-menu";
          runtimeInputs = [pkgs.wayland-shell];
          text = "echo Example | wayland-shell pick --placeholder Example…";
        }}/bin/example-menu"
      ];
    };
  };
}
