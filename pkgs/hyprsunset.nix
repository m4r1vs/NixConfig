{hyprsunset}:
# hyprsunset 0.4.0 sends one global CTM to every output; on HDR outputs
# Hyprland applies the KMS CTM in ST.2084 PQ space where sRGB-gamma
# multipliers are ~4x too strong. Add per-output `output-scale <name> <scale>`
# IPC (upstream hyprwm/hyprsunset#78) so HDR outputs can be scaled without
# weakening nightlight on SDR outputs.
if hyprsunset.version == "0.4.0"
then
  hyprsunset.overrideAttrs (oldAttrs: {
    patches = (oldAttrs.patches or []) ++ [../patches/hyprsunset-0.4.0-per-output-scale.patch];
  })
else hyprsunset
