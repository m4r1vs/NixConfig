_: {
  wallpaper = {
    width = 1114;
    searchMargin = 237;
    role = "secondary";
    placeholder = "Find a Wallpaper…";
    columns = 3;
    rows = 3;
    rowHeight = 234;
    spacing = 8;
    padding = [20 14 14 20];
    rasi = ''
      listview {
        scrollbar: true;
        border-radius: 0px;
      }
      element {
        orientation: vertical;
        padding: 6px;
        spacing: 2px;
        border-radius: 54px 22px 54px 22px;
        background-color: transparent;
        text-color: @on-surface-variant;
        children: [ photo, element-text ];
      }
      element alternate {
        border-radius: 22px 54px 22px 54px;
      }
      /* The current wallpaper */
      element normal.active, element alternate.active {
        background-color: @tertiary-container;
        text-color: @on-tertiary-container;
      }
      element selected.normal {
        border-radius: 0px;
        background-color: transparent;
        text-color: @primary;
      }
      element selected.active {
        border-radius: 0px;
        background-color: transparent;
        text-color: @tertiary;
      }

      /* On top of the photo is a box that shows the cookie once selected */
      photo {
        expand: false;
        orientation: vertical;
        spacing: -190px;
        children: [ picture, cookie ];
      }
      cookie {
        expand: false;
        padding: 95px 0px;
      }
      cookie selected.normal {
        background-image: @photo;
      }
      cookie selected.active {
        background-image: @photo-active;
      }

      /* An icon is square, so this cuts the empty space above and below */
      picture {
        expand: false;
        orientation: horizontal;
        padding: -74px 0px;
        border-radius: 48px 16px 48px 16px;
        children: [ element-icon ];
      }
      picture alternate {
        border-radius: 16px 48px 16px 48px;
      }
      picture selected {
        border-radius: 0px;
      }
      element-icon {
        size: 338px;
      }
      element-text {
        padding: 5px 0px;
        horizontal-align: 0.5;
        font: "SFProDisplay Nerd Font Medium 13";
      }
    '';
  };
}
