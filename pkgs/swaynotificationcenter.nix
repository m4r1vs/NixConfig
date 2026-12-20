{
  swaynotificationcenter,
  fetchFromGitHub,
}:
# Hold-and-enrich notifications, JSON notification queries, GTK 4.24 backdrop blur, DND/muted sound, and execute_command watch fixes
swaynotificationcenter.overrideAttrs {
  src = fetchFromGitHub {
    owner = "m4r1vs";
    repo = "SwayNotificationCenter";
    rev = "2ce9822cee2767fccfccd33dd29194f88ae30505";
    hash = "sha256-tjnmyCcJ9CxuoddPsyYT//r+PV0apBcpCBvi/67YqzY=";
  };
}
