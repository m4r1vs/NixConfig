---
name: install-program
description: Use this skill to install a program on the user's computer.
---

# Installing a program

## Query Nixpkgs

First, use the nixos MCP server to search for the package in nixpkgs (e.g. `nix {"action":"search","query":"[package]"}`).
If the package has multiple versions, query the information for each package and get back to the user so they can decide which package to use.

Some programs can be configured through home-manager. Use the MCP server to find out if the given package is supported by home-manager (`nix {"action":"search","source":"home-manager","query":"[package]"}`).

### Supported by home-manager

1. Create a new module in `home-manager/modules/` called `[package-name].nix`. Use this template:

```nix
{
  lib,
  config,
  pkgs,
  ...
}:
with lib; let
  cfg = config.programs.configured.[package-name];
in {
  options.programs.configured.[package-name] = {
    enable = mkEnableOption "[DESCRIPTION]";
  };
  config = mkIf cfg.enable {
    programs.[package-name-in-home-manager] = {
        # Default config
    };
  };
}
```

2. Enable it in `home-manager/home.nix` under `programs.configured` (e.g. `[package-name].enable = host.isDev;`). Modules are auto-imported but stay off until enabled there; key the condition off the `host` flags (`host.isDesktop`, `host.isGraphical`, `host.isDarwin`, ...).
3. Go through the possible config with the user, educate them on the options and set them according to their needs.

### Not supported by home-manager

1. Add the package to the matching list in `home-manager/packages.nix` — if the package has GUI elements, it should be in graphical or nixos desktop only. Otherwise, every system.

### Dev tools and personal habits go behind `host.isDev`

Downstream hosts (a non-developer's laptop built from this flake, see CLAUDE.md) get everything that is not gated. Anything about development, work or the user's personal habits goes behind `host.isDev`: in `packages.nix` into one of the `host.isDev` lists, for a module as `enable = host.isDev` (or `host.isDev && host.isDesktop`, ...).

### macOS GUI apps

On darwin, GUI apps usually come from Homebrew rather than nixpkgs: add them to `homebrew.casks` (or `brews` for CLI tools only in Homebrew, `masApps` for App Store apps) in `hosts/darwin/default.nix`, or `hosts/darwin/nixbook/default.nix` for that machine only. Search the cask name with `brew search [package]`.

## Not in nixpkgs

If the package does not exist in nixpkgs, search the web for "[Package Name] nixos". Some bleeding edge packages can be added through flake inputs.
Educate the user on the risks and ask if they want to continue. If yes, add the flake input to `flake.nix` and run `nix flake lock` (it adds only the new input; `nix flake update` would bump every input). Later, update just that input with `nix flake update [input]`.
Then edit `nixpkgs.nix` to add the package in the "Own packages / not in nixpkgs" section.

## Rebuilding

Run the command `rebuild` which is defined in the nix configuration to point to the correct command depending on system and hostname.
If it fails, fix the errors until it succeeds. Then ask the user to test the program and ask for feedback.
