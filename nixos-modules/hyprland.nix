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
      };
    };

    security.pam.services = {
      greetd.enableGnomeKeyring = true;
      login.enableGnomeKeyring = true;
      hyprlock.enableGnomeKeyring = true;
    };
    programs = {
      hyprland.enable = true;
      hyprlock.enable = true;
    };
    services = {
      greetd = let
        # Fails closed: if hyprlock exits non-zero (crash, missing config, etc.),
        # exit Hyprland cleanly so greetd falls back to tuigreet.
        # Ignore SIGUSR2 across exec so a signal arriving during dynamic linking
        # before hyprlock's main()/run() arms its handler cannot kill it (140).
        lockSession = pkgs.writeShellScript "hyprland-session-lock" ''
          trap "" USR2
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
        # initial_session autologins directly into Hyprland; tuigreet is only
        # the post-logout/crash fallback. Leaving useTextGreeter off avoids
        # TTYReset/TTYVTDisallocate wiping the retained Plymouth framebuffer.
        useTextGreeter = false;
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

    systemd.services = {
      # NixOS's greetd module sets Type=idle, which stalls up to 5s waiting for
      # unrelated boot jobs after Plymouth has already exited.
      greetd.serviceConfig.Type = mkForce "simple";

      # Keep the final Plymouth splash frame on screen while releasing DRM
      # master so Hyprland/hyprlock can swap directly over it without a black gap.
      plymouth-quit = mkIf config.boot.plymouth.enable {
        serviceConfig.ExecStart = [
          ""
          "-${getExe' config.boot.plymouth.package "plymouth"} quit --retain-splash"
        ];
      };
    };
  };
}
