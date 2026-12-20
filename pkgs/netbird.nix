{
  lib,
  netbird,
  fetchFromGitHub,
}:
# Temporary override until netbird >= 0.85.0 lands in nixos-unstable (and nixpkgs).
if lib.versionOlder netbird.version "0.85.0"
then
  netbird.overrideAttrs (_oldAttrs: {
    version = "0.85.0";
    src = fetchFromGitHub {
      owner = "netbirdio";
      repo = "netbird";
      rev = "v0.85.0";
      hash = "sha256-z5H0NEFbbY1/q02ugpS+MTFsVkVWL/mMr+cypQ3IlEA=";
    };
    vendorHash = "sha256-HooQ/3G0dgKlLw8aBdF4hznLjBC8DxdVw/4HJH8WPIE=";
  })
else netbird
