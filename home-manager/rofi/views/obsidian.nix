{scrollRows, ...}: {
  # An index: folders on the left, notes in a column of their own. Only the
  # selected row has a background
  obsidian = {
    role = "secondary";
    glyph = "󰎚";
    placeholder = "Open Obsidian Note…";
    padding = [22 8 22 12];
    rows = 11;
    rowHeight = 48;
    spacing = 0;
    rasi =
      scrollRows
      + ''
        listview {
          scrollbar: true;
          border-radius: 0px;
        }
        scrollbar {
          padding: 0px 0px 0px 8px;
        }
        element {
          padding: 0px 28px;
          spacing: 20px;
          border-radius: 24px;
          background-color: transparent;
        }
        element selected.normal {
          border-radius: 24px;
        }

        /* The folder */
        element-glyph {
          width: 192px;
          margin: 0px;
          border-radius: 0px;
          horizontal-align: 0;
          background-color: transparent;
          text-color: @on-surface-variant;
          font: "SFProDisplay Nerd Font 12";
        }
        element-glyph selected.normal {
          border-radius: 0px;
          background-color: transparent;
          text-color: @on-primary;
        }
      '';
  };
}
