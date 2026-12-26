{dimHint, ...}: {
  # An index: the notes, and on the right the folder of those that are in one.
  # Only the selected row has a background
  obsidian = {
    role = "secondary";
    glyph = "󰎚";
    placeholder = "Open Obsidian Note…";
    padding = [22 12 22 12];
    rows = 11;
    rowHeight = 48;
    spacing = 0;
    rasi =
      dimHint
      + ''
        listview {
          border-radius: 0px;
        }
        element {
          padding: 0px 28px;
          border-radius: 24px;
          background-color: transparent;
        }
        element selected.normal {
          border-radius: 24px;
        }
      '';
  };
}
