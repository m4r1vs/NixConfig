{
  lib,
  systemArgs,
  ...
}: let
  hasGitlabPat = builtins.pathExists ../../../secrets/gitlab-pat.age;
in {
  configured = {
    darwin.enable = true;
    codeSigning.enable = true;
    nixCache.enable = true;
  };

  # Temporary, to measure how long a deployment takes
  environment.etc."nix-cache-benchmark".text = "1";

  homebrew.casks = [
    "middleclick"
  ];

  age.secrets = lib.optionalAttrs hasGitlabPat {
    gitlab-pat = {
      file = ../../../secrets/gitlab-pat.age;
      owner = systemArgs.username;
      group = "staff";
      mode = "0400";
    };
  };

  networking = {
    computerName = "Marius' NixBook";
    # Bonjour name, so the laptops reach it as nixbook.local (otherwise
    # macOS derives it from computerName: Marius-NixBook.local)
    localHostName = "nixbook";
    hostName = "nixbook";
  };
}
