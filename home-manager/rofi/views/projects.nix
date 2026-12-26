{
  actions,
  computerSearch,
  ...
}: {
  projects = {
    role = "tertiary";
    glyph = "󰉋";
    placeholder = "Search projects…";
    count = false;
    status = true;
    columns = 2;
    rows = 5;
    rowHeight = 92;
    hintBelow = true;
    rasi =
      computerSearch
      + ''
        element selected.normal {
          border-radius: 46px;
        }
      '';
  };
  projects-actions = actions {
    place = "projects";
    glyph = "󰉋";
    placeholder = "Project action…";
  };
}
