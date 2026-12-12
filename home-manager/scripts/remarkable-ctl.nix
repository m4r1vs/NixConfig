{
  pkgs,
  lib,
  helpers,
  host,
  scripts,
  ...
}: let
  ctlPy = pkgs.writers.writePython3 "remarkable-ctl-py" {
    flakeIgnore = ["E501" "W503"];
  } (builtins.readFile ./remarkable-ctl/ctl.py);
in {
  remarkable-ctl = helpers.mkScript {
    name = "remarkable-ctl";
    text = ''
      export REMARKABLE_RMAPI="${pkgs.rmapi}/bin/rmapi"
      export REMARKABLE_DEFUDDLE="${pkgs.defuddle}/bin/defuddle"
      export REMARKABLE_PANDOC="${pkgs.pandoc}/bin/pandoc"
      export REMARKABLE_TYPST="${pkgs.typst}/bin/typst"
      export REMARKABLE_FONT_PATH="${pkgs.reforma-fonts}/share/fonts/opentype"
      export REMARKABLE_BROWSER_CTL="${pkgs.nixos-browser-extension.browser-ctl}/bin/nixos-browser-ctl"
      export REMARKABLE_CLIPBOARD_PASTE=${lib.escapeShellArg helpers.clipboard.paste}
      export REMARKABLE_NOTIFY="${scripts.nixos-notify}"
      export REMARKABLE_ICON_NOTEBOOK="${../../assets/nix-flake/with-notebook.png}"
      export REMARKABLE_ICON_PANICKED="${../../assets/nix-flake/panicked.png}"
      ${lib.optionalString (!host.isDarwin) ''
        export REMARKABLE_ROFI="${pkgs.rofi}/bin/rofi"
      ''}
      exec ${ctlPy} "$@"
    '';
  };
}
