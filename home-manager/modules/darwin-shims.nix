{
  lib,
  config,
  pkgs,
  host,
  ...
}:
with lib; let
  cfg = config.programs.configured.darwin-shims;
  configured = config.programs.configured;
in {
  options.programs.configured.darwin-shims = {
    enable = mkOption {
      type = types.bool;
      default = host.isDarwin && (configured.rofi.enable || configured.waybar.enable);
      description = ''
        DarwinShims, the resident macOS app behind `rofi`, the menu bar items and
        the notifications of `nixos-notify`.
        It shows what rofi.nix (launcher.json) and waybar (menubar.json) write to
        ~/.config/darwin-shims; without its file a part stays off.
      '';
    };
  };
  config = mkIf cfg.enable {
    # darwin-shims and rofi
    home.packages = [pkgs.darwin-shims];
    launchd.agents.darwin-shims = {
      enable = true;
      config = {
        ProgramArguments = [
          "${pkgs.darwin-shims}/Applications/DarwinShims.app/Contents/MacOS/DarwinShims"
        ];
        KeepAlive = true;
        RunAtLoad = true;
        ProcessType = "Interactive";
      };
    };
  };
}
