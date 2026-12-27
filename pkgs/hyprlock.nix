{hyprlock}:
# Patches applied unconditionally (targeting 0.9.7) so an upstream bump
# surfaces cleanly instead of silently dropping options:
# - scale-widgets: `general:scale_widgets` scales widgets from each output's
#   live Wayland scale (mixed-scale multi-monitor, Dual Mode, hotplug).
# - m3-expressive: `input-field` left content padding (`text_pad_left`),
#   animated fail/check fill & font colors (`fail_inner_color`,
#   `check_inner_color`, `fail_font_color`, `check_font_color`), damped
#   `fail_shake` synchronized with `image` (`fail_path`, `check_path`,
#   `fail_shake`), GPU-animated `wavy-progress` widget (Pixel-style flowing
#   music visualizer squiggle that flattens when paused), edge-centered
#   `halign`/`valign` (`left_center`, `right_center`, `top_center`,
#   `bottom_center`), fractional animation speeds, async-signal-safe SIGUSR2
#   via eventfd, text-cache font hashing, empty-placeholder guard, and
#   invalid-image busy-loop fix.
hyprlock.overrideAttrs (oldAttrs: {
  patches =
    (oldAttrs.patches or [])
    ++ [
      ../patches/hyprlock-0.9.7-scale-widgets.patch
      ../patches/hyprlock-0.9.7-m3-expressive.patch
    ];
})
