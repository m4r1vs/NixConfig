{
  question,
  questionSearch,
  pkgs,
  lib,
  ...
}: let
  # What Computer looks like for each kind of question: the part of the picture
  # to show, as its place in 512 x 512
  poses = {
    default = "460x460+38-52";
    with-notebook = "480x480-10-52";
    with-headphones = "470x470+21-44";
    with-microphone = "480x480+22-44";
    sending = "450x450+10+14";
    sleepy = "450x450+46-20";
    with-shield = "470x470+21-44";
  };
  # Twice as large as shown, for scaled monitors
  images =
    pkgs.runCommand "rofi-poses" {nativeBuildInputs = [pkgs.imagemagick];}
    ("mkdir $out\n"
      + lib.concatStrings (lib.mapAttrsToList (name: part: ''
          magick ${../../../assets/nix-flake + "/${name}.png"} -background none -gravity NorthWest \
            -extent ${part} -resize 192x192 -strip $out/${name}.png
        '')
        poses));

  ask =
    questionSearch
    // {
      place = "launcher";
      role = "tertiary";
      placeholder = "Ask Computer…";
      panel = false;
      # The script chooses the pose, with `pose { background-image: @pose-<name>; }`
      rasi =
        ''
          * {
          ${lib.concatStrings (lib.mapAttrsToList (name: _: ''
              pose-${name}: url("${images}/${name}.png", both);
            '')
            poses)}
          }
        ''
        + question {role = "tertiary";}
        + ''
          inputbar {
            children: [ picture, question ];
          }
          picture {
            expand: false;
            width: 96px;
            background-image: @cookie9-tertiary;
            children: [ pose ];
          }
          pose {
            padding: 48px 0px;
            background-image: @pose-default;
          }
        '';
    };
in {
  inherit ask;
  # A reply comes from below left, as a speech bubble
  ask-reply = ask // {searchRadii = [60 60 60 14];};
  # With a question to choose instead of typing one
  ask-offer =
    ask
    // {
      panel = true;
      rows = 1;
      hintBelow = true;
      rasi =
        ask.rasi
        + ''
          /* Only the row and no panel, because typing hides it */
          results {
            spacing: 0px;
            children: [ surface ];
          }
          panel {
            padding: 0px;
            background-color: transparent;
          }
          element {
            padding: 0px 28px 0px 34px;
            spacing: 44px;
          }
          element selected.normal {
            background-color: @tertiary;
            text-color: @on-tertiary;
          }
          element-glyph selected.normal {
            background-color: @on-tertiary;
            text-color: @tertiary;
          }
        '';
    };
}
