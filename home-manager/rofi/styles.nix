# Looks that several views share, as theme for their `rasi`
rec {
  # The icon of a program or website in a row of 72px, on a disc
  appIcon = ''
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

  # Moves a list row by row instead of page by page
  scrollRows = "configuration { scroll-method: 1; }";

  # A second line that steps back
  dimHint = ''
    element-hint normal.normal, element-hint alternate.normal {
      text-color: @on-surface-variant;
    }
  '';

  /*
  Views for `-mesg` or the script's `message` instead of a list, if there is
  nothing to choose: `parent // note "<name of parent>"`
  */
  note = parent: {
    place = parent;
    count = false;
    message = 64;
    rows = 1;
    padding = [12 12 12 12];
    rasi = "listview { enabled: false; }";
  };

  /*
  Square buttons for a few actions: a big glyph, the text below it, and a hint
  below that. The selected one becomes `shape`, an image and the same with
  -active, or a pill. `rest` is the role of the others.
  */
  tile = {
    glyphSize ? 48,
    textSize ? 15,
    radius ? 32,
    shape ? null,
    rest ? "primary-container",
    # Where the content is, 0 is at the top
    align ? "0.5",
  }: let
    selected = suffix:
      if shape == null
      then "border-radius: 100px;"
      else ''border-radius: 0px; background-color: transparent; background-image: @${shape}${suffix};'';
    onRest =
      if builtins.substring 0 7 rest == "surface"
      then "on-surface"
      else "on-${rest}";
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
      background-color: @${rest};
      text-color: @${onRest};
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

  /*
  For a view that takes a question: a taller search field with a line of text
  below the entry, which is `second` (`message` for that of the script, or
  `textbox-hint` for a `hint` that stays), and an image of 96px on the left.
  */
  question = {
    role,
    second ? "message",
    hint ? "",
  }: ''
    inputbar {
      padding: 12px 40px 12px 12px;
      spacing: 22px;
      children: [ textbox-icon, question ];
    }
    textbox-icon {
      width: 96px;
      padding: 21px 0px;
      border-radius: 48px;
      font: "SFProDisplay Nerd Font 34";
    }
    question {
      orientation: vertical;
      spacing: 2px;
      content-align: 0.5;
      children: [ entry, ${second} ];
    }
    entry {
      expand: false;
      font: "SFProDisplay Nerd Font Bold 25";
    }
    ${
      if second == "message"
      then ''
        message {
          padding: 0px;
        }
        textbox {
          text-color: @on-${role}-container;
        }
      ''
      else ''
        textbox-hint {
          expand: false;
          padding: 0px;
          markup: true;
          text-color: @on-${role}-container;
          font: "SFProDisplay Nerd Font 13";
          content: "<span alpha='75%'>${hint}</span>";
        }
      ''
    }
  '';
  # What the view has to set for it
  questionSearch = {
    searchHeight = 120;
    searchRadii = [60 60 60 60];
    count = false;
  };

  /*
  A text to read above the list, from the script's `message` (helpers.rofiQuestion).
  It has to be the first child of the panel.
  */
  reading = {role ? "primary"}: ''
    panel {
      spacing: 4px;
    }
    message {
      padding: 0px;
      border-radius: 32px;
      background-color: @${role}-container;
    }
    /* With the padding here, as rofi measures the text without that of the box */
    textbox {
      padding: 24px 28px;
      text-color: @on-${role}-container;
      /* With a limit, rofi measures text of different sizes */
      max-height: 1000px;
    }
    listview {
      border-radius: 8px 8px 32px 32px;
    }
    element selected.normal {
      background-color: @${role};
      text-color: @on-${role};
    }
    element-glyph selected.normal {
      background-color: @on-${role};
      text-color: @${role};
    }
  '';

  /*
  A timer that asks the script for news, see helpers.rofiJobs. The views that can
  follow have to end it with `poll false`.
  */
  poll = waiting: ''
    configuration {
      timeout {
        delay: ${
      if waiting
      then "0.25"
      else "0"
    };
        action: "kb-custom-19";
      }
    }
  '';

  /*
  Rows with states: `active` is Computer at work, on a cookie, and `urgent` waits
  for the user, on a speech bubble. The glyph is in a `badge`, as an image would
  cover its margin.
  */
  states = {rowHeight ? 72}: ''
    element {
      children: [ badge, lines ];
    }
    badge {
      expand: false;
      orientation: horizontal;
      padding: ${toString ((rowHeight - 52) / 2)}px 0px;
      children: [ element-glyph ];
    }
    element-glyph {
      margin: 0px;
    }
    element normal.urgent, element alternate.urgent {
      background-color: @primary-container;
      text-color: @on-primary-container;
    }
    element selected.urgent {
      border-radius: 36px 36px 36px 10px;
    }
    element-glyph normal.active, element-glyph alternate.active {
      border-radius: 0px;
      background-color: transparent;
      background-image: @cookie9-tertiary;
      text-color: @on-tertiary;
    }
    element-glyph selected.active {
      border-radius: 0px;
      background-color: transparent;
      background-image: @cookie9-on-tertiary;
      text-color: @tertiary;
    }
    element-glyph normal.urgent, element-glyph alternate.urgent {
      border-radius: 26px 26px 26px 6px;
      background-color: @primary;
      text-color: @on-primary;
    }
    element-glyph selected.urgent {
      border-radius: 26px 26px 26px 6px;
    }
  '';

  /*
  The search field of everything that is about Computer, with role tertiary. An
  image repeats where its widget is not square, so this is exactly 64px high.
  */
  computerSearch = ''
    textbox-icon {
      padding: 15px 0px;
      border-radius: 0px;
      background-color: transparent;
      background-image: @cookie9-tertiary;
    }
  '';

  /*
  A submenu of Computer: actions in two columns, and above them what they are
  about, a glyph on a shape and two lines of text (helpers.heyComputerMenu:
  rofi_subject).
  */
  actions = {
    place,
    glyph,
    placeholder,
  }: {
    inherit place glyph placeholder;
    role = "tertiary";
    count = false;
    message = 108;
    columns = 2;
    rows = 4;
    hintBelow = true;
    rasi =
      computerSearch
      + ''
        panel {
          spacing: 4px;
          children: [ subject, listview ];
        }
        subject {
          expand: false;
          orientation: horizontal;
          padding: 16px 28px 16px 16px;
          spacing: 20px;
          border-radius: 32px;
          background-color: @surface-container-high;
          children: [ textbox-subject, message ];
        }
        textbox-subject {
          expand: false;
          width: 72px;
          padding: 15px 0px;
          border-radius: 36px;
          horizontal-align: 0.5;
          vertical-align: 0.5;
          font: "SFProDisplay Nerd Font 25";
          background-color: @secondary-container;
          text-color: @on-secondary-container;
          content: "";
        }
        message {
          expand: true;
          padding: 6px 0px;
        }
        textbox {
          text-color: @on-surface;
          /* With a limit, rofi measures text of different sizes */
          max-height: 1000px;
        }
        listview {
          border-radius: 8px 8px 32px 32px;
        }
      '';
  };
}
