{tile, ...}: let
  # The placeholder is the name of the buds
  buds = {
    glyph = "󰋋";
    placeholder = "Galaxy Buds…";
    count = false;
    status = true;
    columns = 2;
    rows = 5;
    hintBelow = true;
  };

  off = {
    width = 640;
    role = "off";
    glyph = "󰟎";
    rows = 1;
    spacing = 8;
    hintBelow = false;
  };
in {
  inherit buds;
  # With the charge of the left one, the right one and the case above the list,
  # in Pango
  buds-battery =
    buds
    // {
      message = 84;
      rasi = ''
        message {
          padding: 8px 24px 12px;
        }
        textbox {
          /* With one, rofi measures the text instead of its font */
          max-height: 64px;
          text-color: @tertiary;
          horizontal-align: 0.5;
        }
      '';
    };
  buds-off =
    buds
    // off
    // {
      columns = 3;
      rowHeight = 200;
      rasi = tile {
        shape = "cookie-200";
        rest = "surface-container";
      };
    };
  # While the app runs already, there is less to choose from
  buds-off-app =
    buds
    // off
    // {
      rowHeight = 148;
      rasi = tile {
        rest = "surface-container";
        glyphSize = 36;
      };
    };
  buds-profile =
    buds
    // {
      glyph = "󰓃";
      placeholder = "Audio Profile…";
      columns = 1;
      rows = 7;
    };
}
