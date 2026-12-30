{
  pkgs,
  lib,
  helpers,
  host,
  scripts,
  config,
  systemArgs,
  ...
}: let
  ctlPy = pkgs.writers.writePython3 "remarkable-ctl-py" {
    flakeIgnore = ["E501" "W503"];
  } (builtins.readFile ./remarkable-ctl/ctl.py);
  # For the one page that `send-browser --desktop` may need. On macOS that is
  # `rofi`, which is DarwinShims
  hasShell = !host.isDarwin && (hmCfg.programs.configured.wayland-shell.enable or false);
  hmCfg = config.home-manager.users.${systemArgs.username} or {};
  resolvedBrowsers = hmCfg.programs.configured.browser.resolved.all or [];
  heliumBrowser = lib.findFirst (b: b.name == "helium") null resolvedBrowsers;
  heliumBin =
    if (!host.isDarwin) && host.isDesktop && heliumBrowser != null
    then heliumBrowser.exe
    else "";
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
      export REMARKABLE_ICON_NOTEBOOK="nix-mascot-with-notebook"
      export REMARKABLE_ICON_PANICKED="nix-mascot-panicked"
      export REMARKABLE_SSH="${pkgs.openssh}/bin/ssh"
      export REMARKABLE_SCP="${pkgs.openssh}/bin/scp"
      export REMARKABLE_STREAM_BINARY="${pkgs.gomarkablestream}/share/gomarkablestream/gomarkablestream-RM2-lite"
      ${lib.optionalString hasShell ''
        export REMARKABLE_PICK="${hmCfg.programs.wayland-shell.package}/bin/wayland-shell"
      ''}
      ${lib.optionalString (heliumBin != "") ''
        export REMARKABLE_HELIUM="${heliumBin}"
      ''}
      exec ${ctlPy} "$@"
    '';
  };
}
