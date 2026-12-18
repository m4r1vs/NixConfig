/*
Zoomed-out mode (SUPER+G on Hyprland, cmd-g under yabai): a workspace's
tiled windows share a rectangle smaller than the display. Read by
modules/hyprland.nix and hosts/darwin/modules/yabai.nix.

A workspace is zoomed out by default on displays at least `highResMinWidth`
logical px wide, and on any other display only when it is one of
`defaultOnWorkspaces`. Toggling it overrides that until the workspace moves to
another display.

`yabai` and `hyprland` map a display's logical size to one entry per number
of tiled windows (1, 2, 3; the last one also covers more windows). A display
missing from a table scales the entry closest to its size. Each entry is a
rectangle measured from the display's top-left corner, bar included (the
macOS menu bar sits on top, Waybar at the bottom, so the tables differ), and
optionally the layout set when a zoomed-out workspace reaches that count:
  split       share of the first (left) window, 2 or 3 windows
  stackSplit  3 windows: one window left over the full height, the other two
              stacked on the right; share of the upper one
*/
let
  rect = x: y: w: h: {inherit x y w h;};
in {
  highResMinWidth = 2560;
  defaultOnWorkspaces = [4 5 6 7 8];
  yabai = {
    # LG 27GM950B-B at 5K / 2x (also 4K at 1.5x)
    "2560x1440" = [
      (rect 105 90 1907 1236)
      (rect 70 90 2420 1260 // {split = 0.52;})
      (rect 50 70 2440 1300
        // {
          split = 0.587;
          stackSplit = 0.52;
        })
    ];
    # nixbook (MacBook Pro 14", "more space")
    "1800x1169" = [
      (rect 70 90 1200 1020)
      (rect 70 90 1660 1040 // {split = 0.58;})
      (rect 40 60 1720 1080
        // {
          split = 0.435;
          stackSplit = 0.42;
        })
    ];
  };
  # The yabai rectangles moved up by half of Waybar and kept clear of it
  hyprland = {
    "2560x1440" = [
      (rect 105 76 1907 1222)
      (rect 70 76 2420 1246 // {split = 0.52;})
      (rect 50 56 2440 1286
        // {
          split = 0.587;
          stackSplit = 0.52;
        })
    ];
    # worknix (2880x1800 at 1.5x)
    "1920x1200" = [
      (rect 70 76 1405 1037)
      (rect 70 76 1780 1057 // {split = 0.58;})
      (rect 40 46 1840 1090
        // {
          split = 0.435;
          stackSplit = 0.42;
        })
    ];
  };
}
