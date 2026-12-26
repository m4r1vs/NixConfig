{
  question,
  questionSearch,
  reading,
  poll,
  ...
}: let
  # The message is the text above the rows, or the hint if there is none
  search = second:
    questionSearch
    // {
      place = "launcher";
      role = "secondary";
      glyph = "󰗊";
      placeholder = "Translate or rewrite text…";
      rasi =
        question {
          role = "secondary";
          inherit second;
          hint = "de: · de!: · polish: · slack: · formal: · casual: · short: · bullets:";
        }
        + ''
          textbox-icon {
            border-radius: 48px 48px 14px 48px;
          }
        ''
        + poll false;
    };
  text = search "textbox-hint";
  translate =
    text
    // {
      message = 250;
      hintBelow = true;
      rows = 1;
      columns = 3;
      rasi = text.rasi + reading {role = "secondary";};
    };
in {
  inherit translate;
  translate-clipboard = translate // {columns = 2;};
  translate-empty = search "message" // {panel = false;};
  translate-working =
    translate
    // {
      rasi =
        translate.rasi
        + ''
          panel {
            children: [ message ];
          }
        ''
        + poll true;
    };
  translate-failed =
    translate
    // {
      columns = 1;
      rasi =
        translate.rasi
        + ''
          message {
            background-color: @surface-container-high;
          }
          textbox {
            text-color: @on-surface;
          }
        '';
    };
}
