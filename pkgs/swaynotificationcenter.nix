{
  swaynotificationcenter,
  fetchFromGitHub,
}:
# Hold-and-enrich notifications, JSON notification queries, multi-line summary wrapping, GTK 4.24 backdrop blur, DND/muted sound, and execute_command watch fixes
swaynotificationcenter.overrideAttrs {
  src = fetchFromGitHub {
    owner = "m4r1vs";
    repo = "SwayNotificationCenter";
    rev = "b67ca11382bdf59878d4605e64525c93d17a08d4";
    hash = "sha256-jWCZgzMsJWcxE8Yha3IRp/XokONdah5M86+QzdbuQ5U=";
  };
}
