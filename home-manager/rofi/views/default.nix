_: {
  # For the plain `rofi -dmenu` of other programs, as the theme in rofi's config.
  # Without helpers.rofiView, so its size does not depend on the monitor
  default = {
    count = false;
    status = true;
    message = 48;
    rasi = ''
      /* The message is optional here, and `-password` has no rows either */
      results {
        hide-empty: true;
      }
      element {
        padding: 0px 28px 0px 20px;
        children: [ element-icon, element-glyph, element-text, element-hint ];
      }
      element-icon {
        hide-empty: true;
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
  };
}
