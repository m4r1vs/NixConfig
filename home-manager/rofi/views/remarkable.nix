{
  dimHint,
  note,
  scrollRows,
  ...
}: let
  look = {
    role = "secondary";
    glyph = "󰓷";
    count = false;
  };

  # Sheets and folders are images that fill their row and have their own corners,
  # so the list is not clipped and gets a wider frame
  paper =
    look
    // {
      place = "remarkable";
      message = 48;
      padding = [8 20 20 20];
      spacing = 8;
    };
  drawn = {
    image,
    selected,
  }: ''
    listview {
      border-radius: 0px;
    }
    element normal.normal, element alternate.normal {
      border-radius: 0px;
      background-color: transparent;
      background-image: @${image};
    }
    element selected.normal {
      border-radius: 0px;
      background-color: transparent;
      background-image: @${selected};
    }
    /* Glyphs without the disc */
    element-glyph {
      expand: false;
      margin: 0px;
      border-radius: 0px;
      horizontal-align: 0;
      background-color: transparent;
      text-color: inherit;
    }
    element-glyph normal.active, element-glyph alternate.active, element-glyph normal.urgent, element-glyph alternate.urgent, element-glyph selected.normal, element-glyph selected.active, element-glyph selected.urgent {
      border-radius: 0px;
      background-color: transparent;
      text-color: inherit;
    }
    element-text, element-hint {
      expand: false;
      vertical-align: 0;
    }
  '';
in {
  remarkable =
    look
    // {
      width = 860;
      placeholder = "Search reMarkable Actions…";
      message = 44;
      columns = 2;
      rows = 4;
      rowHeight = 84;
      spacing = 8;
      hintBelow = true;
      rasi =
        dimHint
        + ''
          element {
            border-radius: 12px;
          }
          element selected.normal, element selected.active {
            border-radius: 42px;
          }
          /* What matters now: a running screen share, or no pairing */
          element normal.active, element alternate.active {
            background-color: @surface-container;
            text-color: @on-surface;
          }
          element-glyph normal.active, element-glyph alternate.active {
            background-color: @tertiary-container;
            text-color: @on-tertiary-container;
          }
        '';
    };

  # A sheet per document, with the folder above its title
  remarkable-library =
    paper
    // {
      width = 932;
      placeholder = "Search reMarkable Documents…";
      count = true;
      place = null;
      columns = 5;
      rows = 3;
      rowHeight = 184;
      rasi =
        scrollRows
        + drawn {
          image = "sheet";
          selected = "sheet-selected";
        }
        + ''
          element {
            orientation: vertical;
            padding: 18px 10px 0px 18px;
            spacing: 6px;
            /* Only the button for a new list has a hint, its glyph */
            children: [ element-hint, element-glyph, element-text ];
          }
          element normal.active, element alternate.active {
            border-radius: 32px;
          }
          element selected.active {
            border-radius: 64px 64px 64px 20px;
          }
          element-hint {
            font: "SFProDisplay Nerd Font 27";
          }
          element-glyph {
            width: 116px;
            font: "SFProDisplay Nerd Font 10.5";
          }
          element-text {
            max-height: 96px;
            font: "SFProDisplay Nerd Font Semi-Bold 13.5";
          }
        '';
    };

  remarkable-format =
    paper
    // {
      width = 656;
      place = "remarkable-library";
      placeholder = "Choose Format…";
      columns = 2;
      rows = 1;
      rowHeight = 196;
      rasi =
        drawn {
          image = "sheet-wide";
          selected = "sheet-wide-selected";
        }
        + ''
          element {
            orientation: vertical;
            padding: 0px 48px 0px 28px;
            spacing: 4px;
            content-align: 0.5;
            children: [ element-glyph, element-text, element-hint ];
          }
          element-glyph {
            font: "SFProDisplay Nerd Font 30";
          }
          element-text {
            max-height: 52px;
          }
        '';
    };

  # `active` is the default, `urgent` one that does not exist yet
  remarkable-folders =
    paper
    // {
      width = 776;
      glyph = "󰉋";
      placeholder = "Select Folder…";
      columns = 3;
      rows = 3;
      rowHeight = 118;
      rasi =
        scrollRows
        + dimHint
        + drawn {
          image = "folder";
          selected = "folder-selected";
        }
        + ''
          element {
            orientation: vertical;
            /* Centered below the tab */
            padding: 20px 20px 0px 24px;
            spacing: 1px;
            content-align: 0.5;
            children: [ element-text, element-hint ];
          }
          element normal.active, element alternate.active {
            border-radius: 0px;
            background-color: transparent;
            background-image: @folder-active;
          }
          element normal.urgent, element alternate.urgent {
            border-radius: 0px;
            background-color: transparent;
            background-image: @folder-new;
            text-color: @on-surface;
          }
          element selected.active {
            border-radius: 0px;
            background-color: transparent;
            background-image: @folder-selected-active;
          }
          element selected.urgent {
            border-radius: 0px;
            background-color: transparent;
            background-image: @folder-selected;
          }
        '';
    };
  remarkable-folder-new =
    look
    // note "remarkable-folders"
    // {
      width = 680;
      glyph = "󰝰";
      placeholder = "/Reading/Articles";
    };

  # With the URL in the clipboard, or without one
  remarkable-url =
    look
    // {
      width = 680;
      place = "remarkable";
      glyph = "󰌷";
      placeholder = "https://…";
      message = 44;
      rows = 1;
      rowHeight = 76;
    };
  remarkable-url-note =
    look
    // note "remarkable"
    // {
      width = 680;
      glyph = "󰌷";
      placeholder = "https://…";
    };
}
