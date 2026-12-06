/*
The external LG 27GM950B-B. Read by the Hyprland monitor config
(modules/hyprland.nix) and, as `helpers.lgUltragear`, by the
toggle-{hdr,p3,orientation} and sync-external-brightness scripts.
*/
{
  lib,
  modes ? {},
}: let
  toLua = lib.generators.toLua {};
  description = "LG Electronics LG ULTRAGEAR+ 605NTLEM5160";
  output = "desc:${description}";
  resolvedModes =
    {
      sdr = "5120x2880@144.05";
      # HDR needs the 60 Hz mode on worknix; hosts with higher DP bandwidth override this
      hdr = "5120x2880@60.02";
    }
    // modes;
  # Shared by every mode; mode, cm and transform are what the scripts switch
  settings = {
    position = "auto-up";
    scale = 2;
    bitdepth = 10;
    vrr = 1;
    sdrbrightness = 1;
    sdr_min_luminance = 0.005;
    sdr_max_luminance = 380;
  };
  # Lower bound for software SDR-in-HDR brightness scaling (upper 50% of the
  # brightness slider maps 50%..100% -> hdrSdrMinMaxLuminance..settings.sdr_max_luminance).
  hdrSdrMinMaxLuminance = 80;
  baseFieldNames = ["output" "position" "scale" "bitdepth" "vrr" "sdrbrightness" "sdr_min_luminance"];
  formatLuaFields = names:
    lib.concatMapStringsSep ", " (name: "${name} = ${toLua (settings // {inherit output;}).${name}}") names;
  # `output` and `settings` as the fields of a Lua `hl.monitor({ ... })` call
  luaFieldsWithoutSdrMax = formatLuaFields baseFieldNames;
  luaFields = formatLuaFields (baseFieldNames ++ ["sdr_max_luminance"]);
  hdrRefreshLabel = let
    parts = lib.splitString "@" resolvedModes.hdr;
    rate =
      if builtins.length parts >= 2
      then builtins.head (lib.splitString "." (builtins.elemAt parts 1))
      else "";
  in
    if rate != ""
    then "${rate}Hz"
    else resolvedModes.hdr;
in {
  inherit
    description
    output
    settings
    hdrSdrMinMaxLuminance
    baseFieldNames
    formatLuaFields
    luaFieldsWithoutSdrMax
    luaFields
    hdrRefreshLabel
    ;
  modes = resolvedModes;
}
