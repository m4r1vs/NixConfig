let
  gitlab = {
    width = 916;
    glyph = "";
    placeholder = "Search GitLab MRs…";
    rows = 7;
    rowHeight = 76;
    rasi = ''
      /* The space around the glyph is here, as images cover margins */
      element {
        padding: 12px 28px 12px 14px;
      }
      element-glyph {
        margin: 0px;
      }
      /* Number and project, title and branch: a text of two lines and columns */
      element-text {
        tab-stops: [ 128px ];
      }

      /* What the MR wants: `active` is a review and `urgent` still a draft. This
         is a different sign, not a different row */
      element normal.active, element alternate.active, element normal.urgent, element alternate.urgent {
        background-color: @surface-container;
        text-color: @on-surface;
      }
      element-glyph normal.active, element-glyph alternate.active {
        border-radius: 0px;
        background-color: transparent;
        background-image: @cookie-52;
        text-color: @on-tertiary-container;
      }
      element-glyph normal.urgent, element-glyph alternate.urgent {
        border-radius: 0px;
        background-color: transparent;
        background-image: @ring-52;
        text-color: @on-surface;
      }
    '';
  };

  # What can be done with one, next to each other
  actions = {
    inherit (gitlab) width glyph;
    place = "gitlab";
    placeholder = "Select an Action…";
    count = false;
    message = 44;
    columns = 3;
    rows = 1;
    rowHeight = 148;
    spacing = 8;
    rasi = ''
      element {
        orientation: vertical;
        padding: 20px 12px 0px 24px;
        spacing: 10px;
        border-radius: 24px;
      }
      element selected.normal, element selected.active {
        border-radius: 56px 56px 56px 16px;
      }
      element-glyph, element-text {
        expand: false;
        vertical-align: 0;
      }
      element-glyph {
        width: 44px;
        margin: 0px;
        border-radius: 0px;
        horizontal-align: 0;
        background-color: transparent;
        text-color: inherit;
        font: "SFProDisplay Nerd Font 27";
      }
      element-glyph normal.active, element-glyph alternate.active, element-glyph selected.normal, element-glyph selected.active {
        border-radius: 0px;
        background-color: transparent;
        text-color: inherit;
      }
      element-text {
        max-height: 50px;
        font: "SFProDisplay Nerd Font Semi-Bold 13.5";
      }
    '';
  };
in
  {
    note,
    scrollRows,
    ...
  }: {
    gitlab = gitlab // {rasi = scrollRows + gitlab.rasi;};
    gitlab-note = gitlab // note "gitlab";
    gitlab-actions = actions;
    # With those of Computer
    gitlab-actions-wide = actions // {columns = 5;};
  }
