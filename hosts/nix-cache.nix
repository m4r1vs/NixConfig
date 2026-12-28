/*
Uses the private Nix cache on nixner (nixos-modules/server/docs/NIX-CACHE.md),
which CI fills with the closures of our hosts.

It only ever saves work: whatever is missing there, or all of it while the
cache is unreachable, is built locally. Off by default, since a host needs its
key in secrets/secrets.nix to read the password, or a `netrcSecret` of its own.
*/
{
  lib,
  config,
  ...
}:
with lib; let
  cfg = config.configured.nixCache;
in {
  options.configured.nixCache = {
    enable = mkEnableOption "the private Nix cache on nixner";
    netrcSecret = mkOption {
      type = types.path;
      default = ../secrets/nix-cache-netrc.age;
      description = "Age-encrypted netrc file with the login for the cache. A host in its own repository brings one with its own login, which can be revoked without changing the others.";
    };
  };

  config = mkIf cfg.enable {
    age.secrets.nix-cache-netrc.file = cfg.netrcSecret;

    nix.settings = {
      substituters = ["https://nix-cache.niveri.dev"];
      trusted-public-keys = ["nix-cache.niveri.dev-1:0Ivv1AxCrMynK5MvDvjzNnRBWghzVUbVYeAqQq1ZzUk="];
      netrc-file = config.age.secrets.nix-cache-netrc.path;
      # NixOS marks the system itself and its unit files as "always build here"
      always-allow-substitutes = true;
      # Never let the cache hold up a rebuild: build what cannot be downloaded,
      # and give up early on a server that is down or hangs.
      fallback = true;
      # With the default of 5 attempts, one that hangs costs over 100 seconds.
      connect-timeout = 5;
      stalled-download-timeout = 10;
      download-attempts = 3;
      # A path that CI has not uploaded yet may be there a minute later
      narinfo-cache-negative-ttl = 60;
    };
  };
}
