{
  dimHint,
  scrollRows,
  ...
}: {
  # A tile per host, with where it leads to below its name
  ssh = {
    width = 720;
    glyph = "󰆍";
    placeholder = "SSH into a Remote…";
    columns = 3;
    rows = 4;
    rowHeight = 95;
    spacing = 8;
    hintBelow = true;
    rasi =
      dimHint
      + scrollRows
      + ''
        element {
          padding: 0px 20px 0px 28px;
        }
        element normal {
          border-radius: 36px 12px 36px 12px;
        }
        element alternate {
          border-radius: 12px 36px 12px 36px;
        }
        element selected.normal {
          border-radius: 48px;
        }
        element-text {
          font: "SFProDisplay Nerd Font Semi-Bold 18";
        }
      '';
  };
}
