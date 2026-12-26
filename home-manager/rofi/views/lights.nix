{tile, ...}: let
  lights = {
    width = 840;
    glyph = "󰌵";
    placeholder = "Select a Room…";
    count = false;
    status = true;
    columns = 3;
    rows = 3;
    rowHeight = 156;
    spacing = 8;
    # A card per room: the brightness, the name and the scene, and a bulb in the
    # corner. The text has a second line in Pango
    rasi = ''
      element {
        padding: 0px 16px 0px 24px;
        spacing: 8px;
        border-radius: 24px;
        children: [ card, element-glyph ];
      }
      element selected.normal, element selected.urgent, element selected.active {
        border-radius: 32px 32px 80px 32px;
      }
      card {
        orientation: vertical;
        padding: 14px 0px 0px;
        text-color: inherit;
        spacing: 2px;
        children: [ element-hint, element-text ];
      }
      element-hint {
        expand: false;
        max-width: 300px;
        font: "SFProDisplay Nerd Font Bold 33";
      }
      element-text {
        vertical-align: 0.0;
      }
      element-glyph {
        margin: 16px 0px 88px;
      }
    '';
  };

  # Instead of the rooms if there is no bridge
  bridge =
    lights
    // {
      width = 640;
      role = "off";
      glyph = "󰌸";
      status = false;
      columns = 2;
      rows = 1;
      rowHeight = 148;
      rasi = tile {
        rest = "surface-container";
        glyphSize = 36;
      };
    };
in {
  inherit lights;
  lights-room =
    lights
    // {
      place = "lights";
      placeholder = "Action or Brightness %…";
      rows = 7;
      rowHeight = 72;
      spacing = 4;
      hintBelow = true;
      rasi = "";
    };
  lights-unreachable =
    bridge
    // {
      place = "lights";
      placeholder = "Hue Bridge Unreachable";
    };
  lights-setup =
    bridge
    // {
      placeholder = "No Hue Bridge Yet";
      columns = 1;
    };
}
