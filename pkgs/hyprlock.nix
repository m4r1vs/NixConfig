{hyprlock}:
# hyprlock renders lock surfaces at physical pixel resolution but reads
# widget sizes, positions and font_size as raw physical pixels instead of
# scaling them by the Wayland output scale. Add `general:scale_widgets`
# so widgets automatically follow each output's live Hyprland display
# scale (mixed-scale multi-monitor, Dual Mode, hotplug, autologin lock).
# Applied unconditionally (targeting 0.9.7) so an upstream bump surfaces
# cleanly instead of silently dropping `general:scale_widgets`.
hyprlock.overrideAttrs (oldAttrs: {
  patches = (oldAttrs.patches or []) ++ [../patches/hyprlock-0.9.7-scale-widgets.patch];
})
