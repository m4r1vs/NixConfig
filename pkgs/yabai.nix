{
  yabai,
  fetchFromGitHub,
}:
# Upstream master plus macOS 27 scripting addition support (AhsanFazal/yabai),
# resizing/moving windows by holding X or Z with the mouse modifier, and
# configurable space_animation_duration via Dock SA patch
yabai.overrideAttrs {
  version = "7.1.25";
  src = fetchFromGitHub {
    owner = "m4r1vs";
    repo = "yabai";
    rev = "e6bc65356b51bd4ed0b7ac73ddcf4bbd66696d3f";
    hash = "sha256-vzO7ZOvCo2WP6S3fYDw3oVqUEdttXGsrl+6ALtAHhnU=";
  };
}
