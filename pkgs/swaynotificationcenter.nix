{
  lib,
  swaynotificationcenter,
  fetchFromGitHub,
  pantheon,
}:
# Hold-and-enrich notifications, JSON notification queries, actions by ID, multi-line summary wrapping, GTK 4.24 backdrop blur, DND/muted sound, and execute_command watch fixes
swaynotificationcenter.overrideAttrs (old: {
  version = "0.12.7";
  src = fetchFromGitHub {
    owner = "m4r1vs";
    repo = "SwayNotificationCenter";
    rev = "3e408ab1d85e9dbdb08b7fb964e080bf85d41415";
    hash = "sha256-4UA5p6lv7JMheQ9aCtmay/B1LctN6mH2SI/GfDLBuPA=";
  };
  # nixpkgs packages 0.12.6. Since then granite is gone and the fallback config path follows the prefix, so there is no /usr/local left to substitute
  buildInputs = lib.remove pantheon.granite7 old.buildInputs;
  postPatch = ''
    chmod +x build-aux/meson/postinstall.py
    patchShebangs build-aux/meson/postinstall.py
  '';
})
