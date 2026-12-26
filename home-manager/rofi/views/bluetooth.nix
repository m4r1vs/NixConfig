{tile, ...}: let
  bluetooth = {
    glyph = "󰂯";
    placeholder = "Device or Action…";
    count = false;
    status = true;
    columns = 2;
    rows = 6;
    hintBelow = true;
  };
in {
  inherit bluetooth;
  # The placeholder is the name of the device
  bluetooth-device =
    bluetooth
    // {
      place = "bluetooth";
      columns = 4;
      rows = 1;
      rowHeight = 178;
      spacing = 8;
      hintBelow = false;
      rasi =
        tile {
          shape = "cookie-200";
          rest = "surface-container";
          glyphSize = 42;
          align = "0";
        }
        # From the top, so all are in line whether they have a hint or not
        + ''
          element {
            padding: 38px 0px 0px;
          }
          element normal.active, element alternate.active {
            border-radius: 100px;
          }
        '';
    };
  bluetooth-off =
    bluetooth
    // {
      place = "bluetooth";
      role = "off";
      glyph = "󰂲";
      placeholder = "Bluetooth Is Off";
      status = false;
      columns = 1;
      rows = 1;
      rowHeight = 148;
      hintBelow = false;
      rasi = tile {glyphSize = 36;};
    };
}
