{tile, ...}: let
  wifi = {
    width = 640;
    glyph = "󰤨";
    placeholder = "Search Networks…";
    count = false;
    status = true;
    hintBelow = true;
  };
in {
  inherit wifi;
  wifi-password =
    wifi
    // {
      place = "wifi";
      glyph = "󰌾";
      placeholder = "Password…";
      panel = false;
    };
  wifi-off =
    wifi
    // {
      place = "wifi";
      role = "off";
      glyph = "󰤮";
      placeholder = "Wi-Fi Is Off";
      status = false;
      rows = 1;
      rowHeight = 148;
      hintBelow = false;
      rasi = tile {glyphSize = 36;};
    };
}
