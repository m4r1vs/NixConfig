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
    runtimeInputs = [pkgs.nix-output-monitor] ++ pkgs.lib.optional (!isDarwin) pkgs.coreutils;
    text =
      if isDarwin
      then # bash
        ''
          ${pkgs.nh}/bin/nh darwin switch -a ${host.flakePath} -H ${systemArgs.hostname} && sudo yabai --load-sa
        ''
      else #bash
        ''
          switch_system() {
            if [ -f /etc/nixos_active_specialisation ]; then
              SPEC=$(cat /etc/nixos_active_specialisation)
              echo -e "Rebuilding and switching to \e[32mspecialisation\e[0m: \e[33m$SPEC\e[0m\n"
              ${pkgs.nh}/bin/nh os switch -a ${host.flakePath} -H ${systemArgs.hostname} -- --specialisation "$SPEC"
            else
              echo -e "Rebuilding and switching to \e[32mdefault specialisation\e[0m.\n"
              ${pkgs.nh}/bin/nh os switch -a ${host.flakePath} -H ${systemArgs.hostname}
            fi
          }

          if switch_system; then
            ${scripts.nixos-notify} -i ${../../assets/nix-flake/with-packages.svg} -e -h string:synchronous:rebuild "System has been rebuilt" "and I've applied the latest configuration"
          else
            echo -e "\a"
          fi
        '';
  };
}
