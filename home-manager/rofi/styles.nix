# Looks that several views share, as theme for their `rasi`
{
  # The icon of a program or website in a row of 72px, on a disc
  appIcon = ''
    element-icon {
      size: 32px;
      margin: 10px 0px;
      padding: 10px;
      border-radius: 26px;
      background-color: @secondary-container;
    }
    element-icon selected {
      border-radius: 16px;
      background-color: @on-primary;
    }
  '';

  # Moves a list row by row instead of page by page
  scrollRows = "configuration { scroll-method: 1; }";

  # A second line that steps back
  dimHint = ''
    element-hint normal.normal, element-hint alternate.normal {
      text-color: @on-surface-variant;
    }
  '';

  /*
  Views for `-mesg` or the script's `message` instead of a list, if there is
  nothing to choose: `parent // note "<name of parent>"`
  */
  note = parent: {
    place = parent;
    count = false;
    message = 64;
    rows = 1;
    padding = [12 12 12 12];
    rasi = "listview { enabled: false; }";
  };

  /*
  Square buttons for a few actions: a big glyph, the text below it, and a hint
  below that. The selected one becomes `shape`, an image and the same with
  -active, or a pill. `rest` is the role of the others.
  */
  tile = {
    glyphSize ? 48,
    textSize ? 15,
    radius ? 32,
    shape ? null,
    rest ? "primary-container",
    # Where the content is, 0 is at the top
    align ? "0.5",
  }: let
    selected = suffix:
      if shape == null
      then "border-radius: 100px;"
      else ''border-radius: 0px; background-color: transparent; background-image: @${shape}${suffix};'';
    onRest =
      if builtins.substring 0 7 rest == "surface"
      then "on-surface"
      else "on-${rest}";
  in ''
    element {
      orientation: vertical;
      padding: 0px;
      spacing: 4px;
      content-align: ${align};
      border-radius: ${toString radius}px;
      children: [ element-glyph, element-text, element-hint ];
    }
    element normal.normal, element alternate.normal {
      background-color: @${rest};
      text-color: @${onRest};
    }
    element selected.normal, element selected.urgent {
      ${selected ""}
    }
    element selected.active {
      ${selected "-active"}
    }
    element-glyph, element-text, element-hint {
      expand: false;
      horizontal-align: 0.5;
    }
    element-glyph {
      margin: 0px;
      border-radius: 0px;
      background-color: transparent;
      text-color: inherit;
      font: "SFProDisplay Nerd Font ${toString glyphSize}";
    }
    element-glyph normal.active, element-glyph alternate.active, element-glyph normal.urgent, element-glyph alternate.urgent, element-glyph selected.normal, element-glyph selected.urgent, element-glyph selected.active {
      border-radius: 0px;
      background-color: transparent;
      text-color: inherit;
    }
    element-text {
      font: "SFProDisplay Nerd Font Semi-Bold ${toString textSize}";
    }
  '';
}
