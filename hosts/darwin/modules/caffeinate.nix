{
  lib,
  config,
  systemArgs,
  ...
}:
with lib; let
  cfg = config.services.configured.caffeinate;
in {
  /*
  What the scripts `caffeinate` and `coke-up` (home-manager/scripts/caffeinate.nix)
  need on macOS. The launcher and the menu bar item start them.
  */
  options.services.configured.caffeinate = {
    enable = mkEnableOption "toggles that keep the Mac awake, also with the lid closed";
  };

  config = mkIf cfg.enable {
    # Exactly these two commands, since sudo compares the arguments too. The
    # launcher and the menu bar have no terminal to ask for a password in.
    security.sudo.extraConfig = ''
      ${systemArgs.username} ALL=(root) NOPASSWD: /usr/bin/pmset disablesleep 0, /usr/bin/pmset disablesleep 1
    '';

    # Started and stopped by the scripts. As a job of its own it outlives a
    # restart of Nix.app, which would take a child process with it.
    home-manager.users.${systemArgs.username}.launchd.agents.caffeinate = {
      enable = true;
      config = {
        ProgramArguments = ["/usr/bin/caffeinate" "-d" "-i" "-s"];
        RunAtLoad = false;
        KeepAlive = false;
        # By default launchd waits 10 s before it starts a job again
        ThrottleInterval = 1;
      };
    };
  };
}
