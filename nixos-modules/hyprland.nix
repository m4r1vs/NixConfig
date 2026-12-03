{
  lib,
  config,
  pkgs,
  systemArgs,
  ...
}:
with lib; let
  cfg = config.configured.hyprland;
in {
  options.configured.hyprland = {
    enable = mkEnableOption "Enable hyprland tiling window manager as desktop environment";
  };
  config = mkIf cfg.enable {
    environment = {
      systemPackages = with pkgs; [
        wl-clipboard
      ];
      sessionVariables = {
        ELECTRON_OZONE_PLATFORM_HINT = "wayland";
        NIXOS_OZONE_WL = "1";
        QS_ICON_THEME = "Papirus";
      };
    };

    security.pam.services = {
      greetd.enableGnomeKeyring = true;
      login.enableGnomeKeyring = true;
      greetd-password.enableGnomeKeyring = true;
      gdm-password.enableGnomeKeyring = true;
      hyprlock.enableGnomeKeyring = true;
    };
    programs = {
      hyprland = {
        enable = true;
        package = pkgs.hyprland;
      };
      hyprlock = {
        enable = true;
        package = pkgs.hyprlock;
      };
    };
    services = {
      greetd = let
        # Fails closed: if hyprlock exits non-zero (crash, missing config, etc.),
        # exit Hyprland cleanly so greetd falls back to tuigreet.
        lockSession = pkgs.writeShellScript "hyprland-session-lock" ''
          status=0
          ${lib.getExe pkgs.hyprlock} || status=$?
          if [ "$status" -ne 0 ]; then
            ${pkgs.util-linux}/bin/logger -t hyprland-session-lock "hyprlock exited with $status, ending the session"
            ${pkgs.hyprland}/bin/hyprctl dispatch 'hl.dsp.exit()'
          fi
        '';
        startHyprland = pkgs.writeShellScript "start-hyprland-session" ''
          exec ${pkgs.hyprland}/bin/start-hyprland >"$HOME/.hyprland.log" 2>&1
        '';
        # Autologin starts Hyprland already locked (forceLock before monitors,
        # config, or plugins). start-hyprland forwards --locked-cmd across
        # --safe-mode crash restarts so a startup crash can never bypass it.
        startLockedHyprland = pkgs.writeShellScript "start-locked-hyprland-session" ''
          exec ${pkgs.hyprland}/bin/start-hyprland -- --locked-cmd ${lockSession} >"$HOME/.hyprland.log" 2>&1
        '';
      in {
        useTextGreeter = true;
        enable = true;
        settings = {
          # Every session after the first (logout, crash) has to authenticate.
          default_session.command = "${pkgs.tuigreet}/bin/tuigreet --time --cmd ${startHyprland}";
          # Autologin once per boot (the disk was already unlocked with LUKS).
          initial_session = {
            command = "${startLockedHyprland}";
            user = systemArgs.username;
          };
        };
      };
    };
  };
}
