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
  # Hardware Dual Mode (2560x1440@330Hz via DDC/CI VCP 0xB1, write-only).
  # Scale 1 preserves the 2560x1440 logical desktop size of 5K@2x.
  dualMode = {
    mode = "2560x1440@330.12";
    scale = 1;
    vcpFeature = "B1";
    vcpOn = "0x2100";
    vcpOff = "0x2200";
  };
  dualModeSettings = settings // {inherit (dualMode) scale;};
  # Lower bound for software SDR-in-HDR brightness scaling (upper 50% of the
  # brightness slider maps 50%..100% -> hdrSdrMinMaxLuminance..settings.sdr_max_luminance).
  hdrSdrMinMaxLuminance = 80;
  baseFieldNames = ["output" "position" "scale" "bitdepth" "vrr" "sdrbrightness" "sdr_min_luminance"];
  formatLuaFieldsFor = attrs: names:
    lib.concatMapStringsSep ", " (name: "${name} = ${toLua (attrs // {inherit output;}).${name}}") names;
  formatLuaFields = formatLuaFieldsFor settings;
  # `output` and `settings` as the fields of a Lua `hl.monitor({ ... })` call
  luaFieldsWithoutSdrMax = formatLuaFields baseFieldNames;
  luaFields = formatLuaFields (baseFieldNames ++ ["sdr_max_luminance"]);
  luaFieldsDualModeWithoutSdrMax = formatLuaFieldsFor dualModeSettings baseFieldNames;
  luaFieldsDualMode = formatLuaFieldsFor dualModeSettings (baseFieldNames ++ ["sdr_max_luminance"]);
  # jq fragment binding $has5k ("1"/"0"), $dual_mode (mode string or "-"), and $is_dual_mode ("1"/"0")
  # for a Hyprland monitor object; contains no single quotes.
  jqDualModeVars = ''
    ((.availableModes // []) | any(startswith("5120x2880@"))) as $has5k_bool
    | ((.availableModes // []) | map(select(test("^2560x1440@3[0-9]{2}"))) | .[0] // "" | sub("Hz$"; "")) as $dual_mode_raw
    | (if $has5k_bool then "1" else "0" end) as $has5k
    | (if $dual_mode_raw != "" then $dual_mode_raw else "-" end) as $dual_mode
    | (if ($has5k_bool | not) and ($dual_mode_raw != "") then "1" else "0" end) as $is_dual_mode
  '';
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
    dualMode
    dualModeSettings
    hdrSdrMinMaxLuminance
    baseFieldNames
    formatLuaFields
    luaFieldsWithoutSdrMax
    luaFields
    luaFieldsDualModeWithoutSdrMax
    luaFieldsDualMode
    jqDualModeVars
    hdrRefreshLabel
    ;
  modes = resolvedModes;
}
