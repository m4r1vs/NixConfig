_: {
  emoji = {
    width = 842;
    role = "tertiary";
    placeholder = "Find an Emoji…";
    columns = 10;
    rowHeight = 76;
    padding = [18 16 18 20];
    radii = [44 44 44 12];
    rasi = ''
      listview {
        scrollbar: true;
        border-radius: 0px;
      }
      element {
        padding: 0px;
        border-radius: 16px;
        background-color: transparent;
        children: [ element-text ];
      }
      element selected.normal {
        border-radius: 38px 38px 38px 8px;
        background-color: @tertiary;
      }
      element-text {
        horizontal-align: 0.5;
        font: "Apple Color Emoji 36";
      }
    '';
  };
}
