{
  hyprlandPlugins,
  fetchFromGitHub,
}: {
  # hyprtasking in nixos-26.11 (2026-09-20) still targets Hyprland 0.56; bump to
  # upstream's 0.57 commit and apply our macOS Tahoe linear styling patch.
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
}
