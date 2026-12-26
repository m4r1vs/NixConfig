{tile, ...}: let
  power = {
    width = 640;
    glyph = "󰐥";
    placeholder = "Power Menu…";
    count = false;
    columns = 3;
    rows = 2;
    rowHeight = 200;
    spacing = 8;
    rasi = tile {shape = "cookie-200";};
  };
in {
  inherit power;
  # With the actions that not every machine has
  power-wide =
    power
    // {
      width = 848;
      columns = 4;
    };
  power-confirm =
    power
    // {
      place = "power";
      placeholder = "Are you sure?";
      columns = 2;
      rows = 1;
      rowHeight = 148;
      rasi = tile {glyphSize = 36;};
    };
}
