# Marius' Nix Configuration

My multiplatform configuration focused on software development.

## Bootstrapping

Two definitions in `./bootstrap/`: One for graphical environments (Laptop, Desktop, etc.) and one for headless setups.
The ISO can be built using `nix build .#packages.x86_64-linux.bootstrap_local_x86_64` or `nix build .#packages.aarch64-linux.bootstrap_remote_arm64`.
SSH should work out of the box for both setups with my SSH key already marked as trusted.

Use the `help` script in PATH for a refresher on the installation commands.

## Rebuilding

A bash script `rebuild` is in PATH that runs `nh os switch` or `nh darwin switch` depending on the host.

GitHub Actions builds the servers and most workstations on every push to `main` and uploads them to a private [Nix cache](./nixos-modules/server/docs/NIX-CACHE.md). `rebuild` downloads what is there and builds the rest, so it also works without it.

## Global Arguments

The argument `systemArgs` is passed down to all modules both in home-manager, nixos and nix-darwin setups.
It contains global variables such as username, git e-mail and
default theming colors. The variables can be set globally or per-host in `flake.nix`.

## Hosts in other repositories

A machine does not have to be defined here to use this configuration. `examples/downstream` shows a flake that has this one as its input and builds its host with `lib.mkHost`: it gets the desktop, programs and scripts from here and only defines what is specific to that machine. Updating is `nix flake update`.

## NeoVim

I use [lazy.nvim](https://github.com/folke/lazy.nvim) to manage plugins. The plugin versions are not directly pinned to nixpkgs.
However, the lock file is configured to be in `./home-manager/modules/neovim/nvim/` so plugin updates are tracked by git in this repo.

## Overlays

Generally, I use the stable nixpkgs branch. However, I like to use the latest versions of some software.
That is managed in `./nixpkgs.nix`. All overlays are defined there.

## Scripts

I make heavy use of bash scripts for all kinds of purposes. They are all placed in `./home-manager/scripts/` and `scripts` is available
across all home-manager modules. A good example is `nixos-notify` which, depending on platform, uses libnotify or [DarwinShims](https://github.com/m4r1vs/DarwinShims) to show a notification.

## Color Schemes

The primary color palette is inspired by [Flexoki](https://stephango.com/flexoki).
Both graphical NixOS and Darwin installations automatically switch between dark and light variants based on the sun.
There is also a concept of primary and secondary color. These are defined per-wallpaper in the `custom-wallpaper-theme` script.

## Server

Server modules (push-deployed Bun/SvelteKit sites, Bind DNS, ACME, Obsidian sync, GitLab Runners, Minecraft) are defined in `./nixos-modules/server/`. The two servers, `nixner` and `brainix` (both on GCP), deploy every push to `main` by themselves: CI builds the system and `comin` on the server downloads it from the Nix cache.

- [Deployment & Server Architecture](./nixos-modules/server/docs/DEPLOYMENT.md)
- [Hosting Bun/SvelteKit Apps (`bun-sites`)](./nixos-modules/server/docs/BUN-APPS.md)
- [PostgreSQL & GCS Backups](./nixos-modules/server/docs/POSTGRES.md)
- [Nix Cache & CI Builds](./nixos-modules/server/docs/NIX-CACHE.md)
- [Centralized `hey-computer` server (`brainix`)](./nixos-modules/server/docs/BRAINIX.md)
- [Obsidian Vault Sync (LiveSync)](./nixos-modules/server/docs/LIVESYNC.md)
- [Off-Host Alerting & Billing Protection (`nixner`)](./nixos-modules/server/docs/ALERTING.md)

There are also slim Kubernetes-focused hosts `kubenix` (`./hosts/kubenix/`) that are synced to my ArgoCD App of Apps in [argo-apps](https://github.com/m4r1vs/argo-apps). CI does not build them: `comin` on the nodes follows `main` and builds there.

## Secure Boot

`configured.limine.secureboot` also turns on TPM auto-unlock of the LUKS root volume (`nixos-modules/tpm-unlock/`).
Before switching it on, read the host's pins with `./read-tpm-unlock-values.sh` and set `configured.tpmUnlock`; the order of the steps matters, see `TPM_HARDENINGS.md`.
Then enrol the TPM:

```text
sudo systemd-cryptenroll --wipe-slot=tpm2 --tpm2-device=auto --tpm2-pcrs=0+7 /dev/disk/by-partlabel/luks
```
