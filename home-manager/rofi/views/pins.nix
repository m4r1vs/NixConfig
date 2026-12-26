{
  appIcon,
  dimHint,
  ...
}: {
  # The pinned tabs of the browser, like the programs of the launcher
  pins = {
    glyph = "󰐃";
    placeholder = "Jump to Pinned Tab…";
    hintBelow = true;
    rasi =
      appIcon
      + dimHint
      + ''
        element {
          children: [ element-icon, element-glyph, lines ];
        }
        /* The glyph is for tabs without an icon */
        element-icon {
          hide-empty: true;
        }
      '';
  };
}
