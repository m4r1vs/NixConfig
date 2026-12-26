{tile, ...}: let
  airdrop = {
    glyph = "󰐻";
    placeholder = "AirDrop…";
    count = false;
    status = true;
    columns = 2;
    rows = 4;
    hintBelow = true;
  };

  # Receivers are circles, and what else can be done is not
  target = {
    width = 640;
    glyph = "󰕒";
    placeholder = "Send to…";
    count = false;
    status = true;
    columns = 3;
    rows = 3;
    rowHeight = 200;
    spacing = 8;
    rasi =
      tile {
        shape = "cookie-200";
        rest = "surface-container";
        align = "0";
      }
      # From the top, so the names are in line. They can have two lines
      + ''
        element {
          padding: 36px 32px 0px;
        }
        element normal.normal, element alternate.normal {
          border-radius: 100px;
        }
        element-text {
          max-height: 50px;
        }
      '';
  };

  # Without a list
  input = {
    width = 640;
    count = false;
    panel = false;
  };
in {
  inherit airdrop;
  airdrop-target = target;
  airdrop-target-wide =
    target
    // {
      width = 848;
      columns = 4;
    };
  airdrop-name =
    input
    // {
      glyph = "󰌌";
      placeholder = "Device Name…";
    };
  airdrop-url =
    input
    // {
      glyph = "󰌷";
      placeholder = "https://…";
    };
}
