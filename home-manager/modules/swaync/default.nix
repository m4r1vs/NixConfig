{
  osConfig,
  config,
  lib,
  pkgs,
  scripts,
  systemArgs,
  ...
}:
with lib; let
  cfg = config.services.configured.swaync;
  makeSound =
    pkgs.writeShellScript "make-sound"
    # bash
    ''
      ${getExe pkgs.mpv} --no-video --no-config --no-terminal --really-quiet --volume=70 ${osConfig.configured.system-sounds.notification.soundFile} </dev/null >/dev/null 2>&1 &
    '';
  modes = ["dark" "light"];
  styleFile = mode: ".theme/swaync/style-${mode}.css";
  style = mode:
    import ./style.nix {
      inherit lib mode;
      inherit (systemArgs) hostname;
      dir = "${config.home.homeDirectory}/.theme/swaync/${mode}";
      mascot = ../../../assets/nix-flake/power-saving.png;
    };
in {
  options.services.configured.swaync = {
    enable = mkEnableOption "Sway Notification-Center";

    holdForHeyComputer = mkOption {
      type = types.bool;
      default =
        (config.programs.configured.hey-computer.enable or false)
        && ((config.programs.configured.hey-computer.mode or "daemon") == "daemon");
      description = ''
        Enable the SwayNC hold-and-enrich pipeline (`hc-hold-enabled`) so
        normal-urgency notifications are briefly checked by `hey-computer`
        before rendering (disabled automatically in Host Node mode).
      '';
    };

    holdMaxSeconds = mkOption {
      type = types.int;
      default = 60;
      description = ''
        Maximum number of seconds SwayNC holds a notification waiting for
        `hey-computer` before failing open to the raw notification.
      '';
    };

    holdApps = mkOption {
      type = types.listOf types.str;
      default = [];
      description = ''
        Case-insensitive regexes matched against `app_name` or `desktop_entry`
        to hold. Empty holds all non-excluded normal-urgency notifications,
        relying on fast deterministic filters in SwayNC and `hey-computer`.
      '';
    };

    holdExcludeApps = mkOption {
      type = types.listOf types.str;
      default = [
        "^${systemArgs.hostname}$"
        "^spotify[-_]?player$"
        "^spotify$"
      ];
      description = ''
        Case-insensitive regexes matched against `app_name` or `desktop_entry`
        to exclude from holding (defaults to excluding host-origin
        `nixos-notify` alerts and transient Spotify track notifications).
      '';
    };
  };
  config = mkIf cfg.enable {
    # custom-dark-light-theme links one of them to ~/.config/swaync/style.css
    home.file = listToAttrs (map (mode: nameValuePair (styleFile mode) {text = style mode;}) modes);

    # Without it, a rebuild stops swaync before systemd has read the new unit. The
    # client of Waybar asks for it at once, so D-Bus starts the old version again
    systemd.user.services.swaync.Unit.X-SwitchMethod = "restart";
    systemd.user.services.swaync.Unit.X-Restart-Triggers =
      [
        "${pkgs.swaynotificationcenter}"
        "${pkgs.nix-mascot-icons}"
        "${pkgs.hey-computer-icons}"
        "${scripts.material-theme}"
      ]
      ++ map (mode: "${config.home.file.${styleFile mode}.source}") modes;

    services.swaync = {
      enable = true;
      package = pkgs.swaynotificationcenter;
      settings = {
        positionX = "right";
        control-center-positionX = "right";
        positionY = "top";
        layer = "overlay";
        text-empty = "All caught up";
        control-center-layer = "top";
        layer-shell = true;
        cssPriority = "user";
        control-center-margin-top = 0;
        control-center-margin-bottom = 0;
        control-center-margin-right = 0;
        control-center-margin-left = 0;
        notification-2fa-action = false;
        notification-inline-replies = true;
        # Icons have their size in style.nix
        notification-icon-size = -1;
        notification-image-mask = true;
        notification-image-color = true;
        notification-image-backdrop = true;
        # The width of a card without its padding, and 16:9
        notification-body-image-width = 448;
        notification-body-image-height = 252;
        notification-summary-lines = 6;
        notification-group-count = true;
        short-timestamps = true;
        spring-animations = true;
        wavy-progress = true;
        hc-hold-enabled = cfg.holdForHeyComputer;
        hc-hold-max-seconds = cfg.holdMaxSeconds;
        hc-hold-apps = cfg.holdApps;
        hc-hold-exclude-apps = cfg.holdExcludeApps;
        notification-visibility = {
          spotify = {
            state = "transient";
            override-urgency = "low";
            app-name = "(?i)^spotify([-_]?player)?$";
          };
          spotify-desktop = {
            state = "transient";
            override-urgency = "low";
            desktop-entry = "(?i)^spotify([-_]?player)?$";
          };
        };
        script-continue-on-match = true;
        script-fail-notify = false;
        widgets = [
          "title"
          "notifications"
        ];
        widget-config = {
          title = {
            text = "Notifications";
            clear-all-button = true;
            button-text = "󰎟";
            dnd-button = true;
            dnd-button-text = "󰖔";
          };
          notifications = {};
        };
        scripts = mkIf (osConfig.configured.system-sounds.enable && osConfig.configured.system-sounds.notification.enable) {
          sounds_normal = {
            exec = makeSound;
            urgency = "Normal";
            skip-on-dnd = true;
          };
          sounds_critical = {
            exec = makeSound;
            urgency = "Critical";
            skip-on-dnd = true;
          };
        };
      };
    };
  };
}
