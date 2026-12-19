/*
Hyprland scratchpads and popups: each lives on its own special workspace,
and the workspace's gaps_out shrink the tiled area to a rectangle chosen for
the display it is shown on (modules/hyprland.nix), so its windows simply
tile into it.

Keyed by special workspace name, then by a display's logical size; a display
missing from an entry scales the rectangle closest to its size. Rectangles
are measured from the display's top-left corner, Waybar (at the bottom)
included, like zoomedOut.nix.
  layout       Hyprland layout of the workspace (default "dwindle")
  columnWidth  share of the display per column of a "scrolling" workspace
*/
let
  rect = x: y: w: h: {inherit x y w h;};
  # The LG's 3-window zoomed-out rectangle sets hey-computer's top and bottom there
  lgZoom = builtins.elemAt (import ./zoomedOut.nix).hyprland."2560x1440" 2;
  # Centered in the area above Waybar (28 px)
  centered = w: h: dw: dh: rect ((dw - w) / 2) ((dh - 28 - h) / 2) w h;
  popup = w: h: {
    sizes = {
      "2560x1440" = centered w h 2560 1440;
      "1920x1200" = centered w h 1920 1200;
    };
  };
in {
  spotify_player.sizes = {
    "2560x1440" = rect 480 127 1600 1158;
    "1920x1200" = rect 360 106 1200 961;
  };
  yazi = popup 1400 700;
  fastfetch = popup 1220 740;
  weather = popup 1200 800;
  asciiquarium = popup 1200 800;
  astroterm = popup 1200 800;
  hey_computer = {
    layout = "scrolling";
    sizes = {
      "2560x1440" = rect 8 lgZoom.y (2560 - 16) lgZoom.h // {columnWidth = 0.4;};
      "1920x1200" = rect 8 8 (1920 - 16) (1200 - 28 - 16) // {columnWidth = 0.5;};
    };
  };
}
