{tile, ...}: {
  powermode = {
    width = 712;
    glyph = "󰁹";
    placeholder = "Power Mode…";
    count = false;
    status = true;
    columns = 4;
    rows = 1;
    rowHeight = 232;
    spacing = 8;
    rasi =
      tile {
        rest = "surface-container";
        glyphSize = 60;
        radius = 20;
        align = "0";
      }
      # From the top, so the active one with its hint is in line with the others
      + ''
        element {
          padding: 48px 0px 0px;
        }
      '';
  };
}
