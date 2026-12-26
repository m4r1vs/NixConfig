{
  rofi,
  rofi-unwrapped,
}:
/*
What the views in home-manager/rofi need and rofi lacks. All of it is off
unless a theme or script asks for it, apart from fixes: a timeout acts at once
and not at the next key, a list with several columns and `flow: horizontal` is as
high as its rows (not as its entries), and the scrollbar is hidden when there is
nothing to scroll.

Themes:
- listview `element-height`: height of the rows, instead of that of their font
- listview `variable-height: true`: rows as high as their text (at least
  `element-height`), in a list that grows up to `max-height` and then scrolls by
  pixels. One column only
- text `max-height` wraps and then cuts it, `max-width` limits its width
- `element-icon { hide-empty: true; }` takes no space in rows without an icon
- a box around the list with `hide-empty: true` is only there with rows or a
  message in it
- box `content-align` centers (0.5) children that do not expand
- widgets `element-hint` and `element-glyph` for the row options below

Scripts, and rows of -dmenu:
- row options `hint` and `glyph`: plain text, not searched. Unlike an icon, a
  glyph follows the colors of the selection
- `\0layout\x1f<theme>` is `theme` for one with other widgets or sizes. It
  replaces the view in place, so no key gets lost between two menus
  It also starts its `configuration { timeout {…} }`, or ends it with
  `delay: 0`: a script can start slow work and ask with it for the result

Applied unconditionally (targeting 2.1.1), so that an update of rofi shows if it
no longer fits.
*/
rofi.override {
  rofi-unwrapped = rofi-unwrapped.overrideAttrs (oldAttrs: {
    patches = (oldAttrs.patches or []) ++ [../patches/rofi-2.1.1-rows-and-layout.patch];
  });
}
