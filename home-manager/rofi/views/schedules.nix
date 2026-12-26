{
  actions,
  computerSearch,
  states,
  ...
}: {
  # Cards with the time as the largest text. The script writes the name and the
  # time as `display`, and what is below as hint
  schedules = {
    role = "tertiary";
    glyph = "󰥔";
    placeholder = "Search schedules…";
    count = false;
    status = true;
    columns = 2;
    rows = 4;
    rowHeight = 124;
    hintBelow = true;
    rasi =
      computerSearch
      + states {rowHeight = 124;}
      + ''
        element {
          padding: 0px 18px 0px 24px;
          spacing: 12px;
          children: [ lines, badge ];
        }
        element selected.normal, element selected.active {
          border-radius: 48px;
        }
        element-text {
          markup: true;
          /* With a limit, rofi measures text of different sizes. But it places the
             hint as if both lines had this font, so it is their average */
          max-height: 1000px;
          font: "SFProDisplay Nerd Font 20.5";
        }
      '';
  };
  schedules-actions = actions {
    place = "schedules";
    glyph = "󰥔";
    placeholder = "Schedule action…";
  };
}
