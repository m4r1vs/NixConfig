{
  question,
  questionSearch,
  reading,
  poll,
  ...
}: let
  hint = "Wolfram|Alpha first, then Computer · start with . to ask Computer directly";
  calc = second:
    questionSearch
    // {
      place = "launcher";
      glyph = "󰃬";
      placeholder = "Ask a Question…";
      panel = false;
      rasi =
        question {
          role = "primary";
          inherit second hint;
        }
        + ''
          textbox-icon {
            border-radius: 0px;
            background-color: transparent;
            background-image: @clover-primary;
          }
        ''
        + poll false;
    };
  # The message is the answer here, so the hint is a textbox
  asked = calc "textbox-hint";
  answer =
    asked
    // {
      panel = true;
      message = 250;
      hintBelow = true;
      rows = 1;
      columns = 3;
      rasi = asked.rasi + reading {};
    };
in {
  # Not a textbox: without a message or rows, rofi does not draw the images that
  # it loaded after the window was there
  calc = calc "message";
  calc-answer = answer;
  calc-working =
    answer
    // {
      rasi =
        answer.rasi
        + ''
          panel {
            children: [ message ];
          }
        ''
        + poll true;
    };
  # An answer of Computer can be opened as well
  calc-computer =
    answer
    // {
      columns = 2;
      rows = 2;
      rasi = asked.rasi + reading {role = "tertiary";};
    };
  calc-failed =
    answer
    // {
      columns = 1;
      rasi =
        answer.rasi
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
