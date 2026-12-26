{appIcon, ...}: {
  # Name and description are one text of two lines
  launcher = {
    placeholder = "Launch a Program…";
    rasi =
      appIcon
      + ''
        element {
          children: [ element-icon, element-text ];
        }
      '';
  };
}
