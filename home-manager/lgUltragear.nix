/*
The external LG 27GM950B-B. Read by the Hyprland monitor config
(modules/hyprland.nix) and, as `helpers.lgUltragear`, by the
toggle-{hdr,p3,orientation} and sync-external-brightness scripts.
*/
{lib}: let
  toLua = lib.generators.toLua {};
in rec {
  description = "LG Electronics LG ULTRAGEAR+ 605NTLEM5160";
  output = "desc:${description}";
  modes = {
    sdr = "5120x2880@144.05";
    # HDR needs the 60 Hz mode
    hdr = "5120x2880@60.02";
  };
  # Shared by every mode; mode, cm and transform are what the scripts switch
  settings = {
    position = "auto-up";
    scale = 2;
    bitdepth = 10;
    vrr = 1;
    sdrbrightness = 1.2;
    sdr_min_luminance = 0.005;
    sdr_max_luminance = 300;
  };
  # `output` and `settings` as the fields of a Lua `hl.monitor({ ... })` call
  luaFields =
    lib.concatMapStringsSep ", " (name: "${name} = ${toLua (settings // {inherit output;}).${name}}")
    ["output" "position" "scale" "bitdepth" "vrr" "sdrbrightness" "sdr_min_luminance" "sdr_max_luminance"];
}
