{
  lib,
  hyprlandPlugins,
  fetchFromGitHub,
}: {
  # Hyprland 0.57.2 plugin fixes:
  # - hyprtasking in nixos-26.11 (2026-09-20) still targets Hyprland 0.56; bump to
  #   upstream's 0.57 commit and apply our macOS Tahoe linear styling patch.
  # - hypr-dynamic-cursors in nixos-26.11 (2026-07-21) lacks the 0.57 render context
  #   fix (landed upstream as 2026-10-05).
  hyprtasking = hyprlandPlugins.hyprtasking.overrideAttrs (oldAttrs: {
    version = "0-unstable-2026-12-01";
    src = fetchFromGitHub {
      owner = "raybbian";
      repo = "hyprtasking";
      rev = "ad97f082d661f521f783749c50caad9e2509f9d8";
      hash = "sha256-Wmby6ZVAKaYbJU1m1ADIjKKcPcGl8fYTtaWuNHtaGRw=";
    };
    patches = (oldAttrs.patches or []) ++ [../patches/hyprtasking-macos-tahoe.patch];
  });
  hypr-dynamic-cursors =
    if lib.versionOlder hyprlandPlugins.hypr-dynamic-cursors.version "0-unstable-2026-10-05"
    then
      hyprlandPlugins.hypr-dynamic-cursors.overrideAttrs (_oldAttrs: {
        version = "0-unstable-2026-10-05";
        src = fetchFromGitHub {
          owner = "VirtCode";
          repo = "hypr-dynamic-cursors";
          rev = "2a8d0b735328d874a78ca93b2f201649f712a74a";
          hash = "sha256-PSt/SRtemvsoGYNFJ7YLiXGxT8EJe3AhmGwt5Vt79aA=";
        };
      })
    else hyprlandPlugins.hypr-dynamic-cursors;
}
