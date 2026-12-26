_: {
  # Name and description are one text of two lines
  launcher = {
    placeholder = "Launch a Program…";
    rasi = ''
      element {
        children: [ element-icon, element-text ];
      }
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
  };
}
