{note, ...}: let
  # Slips of paper as high as their text, with an image, a swatch or a sign for
  # what is not just text on the right. scripts/rofi-cliphist/rows.py cuts the
  # text for this width, these fonts and 8 lines.
  cliphist = {
    width = 860;
    role = "tertiary";
    glyph = "󰅌";
    placeholder = "Search your Clipboard…";
    variable = true;
    rows = 9;
    rowHeight = 64;
    rasi = ''
      element {
        padding: 14px 28px;
        spacing: 24px;
        border-radius: 8px;
        children: [ element-text, element-glyph, element-icon ];
      }
      element selected.normal {
        border-radius: 36px;
        background-color: @tertiary;
        text-color: @on-tertiary;
      }
      element-text {
        max-height: 206px;
        font: "SFProDisplay Nerd Font Medium 13.5";
      }

      /* They may use more of the row than the text */
      element-icon {
        hide-empty: true;
        size: 192px;
        margin: -6px -20px -6px 0px;
        horizontal-align: 1.0;
      }
      element-glyph {
        width: 64px;
        margin: -6px -20px -6px 0px;
        border-radius: 22px;
        background-color: @tertiary-container;
        text-color: @on-tertiary-container;
      }
      element-glyph selected.normal {
        border-radius: 22px;
        background-color: @on-tertiary;
        text-color: @tertiary;
      }
    '';
  };
in {
  inherit cliphist;
  cliphist-note = cliphist // note "cliphist";
}
