# A see-through window on Linux, for the glass of the theme "Hey Computer"
{obsidian}:
obsidian.overrideAttrs (old: {
  postFixup =
    (old.postFixup or "")
    + ''
      substituteInPlace $out/bin/obsidian \
        --replace-fail '/bin/electron" ' '/bin/electron" -r ${./glass.js} '
    '';
})
