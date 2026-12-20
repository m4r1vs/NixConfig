{awww}:
# awww 0.12.1 never drops a torn-down wallpaper, so every output removal (monitor
# sleep/replug) leaks one full-resolution wl_shm memfd, ~56 MiB on a 5K screen.
# Backport of LGFae/awww a6f8bff7f7, unreleased after 0.12.1; delete this and the
# patch once nixpkgs ships a newer release.
if awww.version == "0.12.1"
then
  awww.overrideAttrs (oldAttrs: {
    patches = (oldAttrs.patches or []) ++ [../patches/awww-0.12.1-memfd-leak.patch];
  })
else awww
