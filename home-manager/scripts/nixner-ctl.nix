/*
Read-only operational diagnostics CLI for the remote `nixner` GCP NixOS server (`ssh nixner`).
*/
{
  pkgs,
  helpers,
  ...
}: let
  ctlPy = pkgs.writers.writePython3 "nixner-ctl-py" {
    flakeIgnore = ["E501" "W503"];
  } (builtins.readFile ./nixner-ctl/ctl.py);
in {
  nixner-ctl = helpers.mkScript {
    name = "nixner-ctl";
    runtimeInputs = [pkgs.openssh];
    text = ''
      export NIXNER_SSH_BIN="${pkgs.openssh}/bin/ssh"
      exec ${ctlPy} "$@"
    '';
  };
}
