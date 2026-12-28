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
# - transitions: what labels and images do when their content changes, with
#   `transition = none|fade|wave` on each of them (`none` is the default). In a
#   `wave`, new letters come in from the top and push the old ones out, one a
#   little after the other (`transition_stagger` in ms, `transition_distance`
#   in em), while words and digits that stay the same stay in place. Speed and
#   curve are the animations `labelTransition` and `imageTransition`. An image
#   comes down inside its `rounding`, which stays in place (one with a border
#   or a rotation fades instead). Labels can have a `max_width`, and the state
#   file of `wavy-progress` can end with two colors (`rrggbb`, active and
#   track). Polling a label whose text is the same no longer draws a frame,
#   and reloaded images are right on new outputs.
hyprlock.overrideAttrs (oldAttrs: {
  patches =
    (oldAttrs.patches or [])
    ++ [
      ../patches/hyprlock-0.9.7-scale-widgets.patch
      ../patches/hyprlock-0.9.7-m3-expressive.patch
      ../patches/hyprlock-0.9.7-transitions.patch
    ];
})
