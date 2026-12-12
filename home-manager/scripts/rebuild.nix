{
  helpers,
  host,
  pkgs,
  scripts,
  systemArgs,
  ...
}: let
  inherit (host) isDarwin;
in {
  # sudo (and yabai on darwin) come from the system, never from runtimeInputs
  rebuild = helpers.mkScript {
    name = "rebuild";
    # nix-output-monitor in PATH lets nh show rich output
    runtimeInputs = [pkgs.nix-output-monitor];
    text =
      if isDarwin
      then # bash
        ''
          ${pkgs.nh}/bin/nh darwin switch -a ${host.flakePath} -H ${systemArgs.hostname} && sudo yabai --load-sa
        ''
      else #bash
        ''
          if ${pkgs.nh}/bin/nh os switch -a ${host.flakePath} -H ${systemArgs.hostname}; then
            ${scripts.nixos-notify} -n nix-mascot-with-packages -e -h string:synchronous:rebuild "System has been rebuilt" "and I've applied the latest configuration"
          else
            echo -e "\a"
          fi
        '';
  };
}
