/*
Titles, subtitles, watch progress and the watchlist of Stremio, for Computer on brainix
(`hosts/nixner/stremio-watchlist.nix` is the other side).
*/
{pkgs, ...}: {
  stremio-ctl = pkgs.writers.writePython3 "stremio-ctl" {
    flakeIgnore = ["E501" "W503"];
  } (builtins.readFile ./stremio-ctl/ctl.py);
}
