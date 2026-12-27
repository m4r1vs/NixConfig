{
  lib,
  swaynotificationcenter,
  fetchFromGitHub,
  nix-mascot-notification-icons,
  pantheon,
}:
/*
Our fork. For hey-computer and scripts: hold-and-enrich notifications, JSON
queries, actions by ID. For the Material 3 look (modules/swaync): classes for each
app, images cut into a shape, group counts, springs, the wavy progress indicator,
short timestamps and the Do Not Disturb button in the title. Besides, multi-line
summaries and fixes.
*/
swaynotificationcenter.overrideAttrs (old: {
  version = "0.12.7";
  src = fetchFromGitHub {
    owner = "m4r1vs";
    repo = "SwayNotificationCenter";
    rev = "cc2b63d2f87fcadd6f45d070665bbdcdb7eb3927";
    hash = "sha256-UzLbEQ3sTB1oPG6EYZ1K3LjHx0vsIlQb5HpWa1HpA3s=";
  };
  # nixpkgs packages 0.12.6. Since then granite is gone and the fallback config path follows the prefix, so there is no /usr/local left to substitute
  buildInputs = lib.remove pantheon.granite7 old.buildInputs;
  postPatch = ''
    chmod +x build-aux/meson/postinstall.py
    patchShebangs build-aux/meson/postinstall.py
  '';
  # Before the icon themes of the system, which have the plain mascot
  preFixup =
    (old.preFixup or "")
    + ''
      gappsWrapperArgs+=(--prefix XDG_DATA_DIRS : "${nix-mascot-notification-icons}/share")
    '';
})
