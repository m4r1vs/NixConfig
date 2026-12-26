# Looks that several views share, as theme for their `rasi`
{
  /*
  Square buttons for a few actions: a big glyph, the text below it, and a hint
  below that. The selected one becomes `shape`, an image and the same with
  -active, or a pill.
  */
  tile = {
    glyphSize ? 48,
    textSize ? 15,
    radius ? 32,
    shape ? null,
    # Where the content is, 0 is at the top
    align ? "0.5",
  }: let
    selected = suffix:
      if shape == null
      then "border-radius: 100px;"
      else ''border-radius: 0px; background-color: transparent; background-image: @${shape}${suffix};'';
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
      background-color: @primary-container;
      text-color: @on-primary-container;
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
