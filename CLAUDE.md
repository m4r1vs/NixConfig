# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Commits

**Commit your changes** once they are complete and verified, grouping related work into focused commits. Prefix subjects with `<scope>: ` (or `fix(<scope>): ` for bug fixes) using the affected module, script, or program followed by a concise, lowercase imperative summary without a trailing period. Omit the body for trivial changes; for non-trivial changes, add a short body explaining why the change was needed and any notable behavior changes or caveats.

## Repository Overview

Multi-platform Nix flake configuring NixOS, nix-darwin, and WSL hosts with home-manager. Stable nixpkgs (`nixos-26.11`) is the base; selected packages come from nixpkgs master or overlays.

## Commands

- `rebuild` — script in PATH on every host; runs `nh os switch` or `nh darwin switch` (asks before activating) on `configured.host.flakePath` for the current host.
- `sudo nixos-rebuild switch --flake ~/NixConfig/#<host>` — manual equivalent.
- `nixos-rebuild build --flake .#<host>` — build without switching (useful to verify a config change evaluates and compiles).
- `nix build .#packages.x86_64-linux.bootstrap_local_x86_64` / `.#packages.aarch64-linux.bootstrap_remote_arm64` — build install ISOs.
- `nix flake check` — runs the pre-commit hooks and `eval-hosts`, which evaluates every host of the current system (a host that stops evaluating fails the check). Works on Linux. From darwin, `nix build .#checks.aarch64-darwin.{eval-hosts,pre-commit-check}` covers nixbook and the hooks, and `nix build --dry-run .#checks.x86_64-linux.eval-hosts` evaluates the x86_64 hosts (worknix, nixpad, desknix, brainix, nixner, winix, the x86 ISO) and `examples/downstream`. The aarch64-linux hosts (virtnix, kubenix, the arm ISO) cannot be evaluated there, since falkenberg (`hosts/kubenix/kubernetes.nix`) needs an aarch64-linux build during evaluation.
- `nix develop -c <command>` — provides `gcloud` (needed for `ssh brainix`) and `wrangler` (Cloudflare R2, the storage of the Nix cache).
- Format Nix files with `alejandra` (the formatter used throughout this repo).

## Architecture

### systemArgs threading

Every host in `flake.nix` defines a `systemArgs` attrset (username, git identity, hostname, `theme` from `makeTheme.nix`, `system`, and for servers ipv4/ipv6/domain). It is injected via `config._module.args` and is available as the `systemArgs` argument in **every** NixOS, darwin, and home-manager module.

### Host kind (`configured.host`)

`hosts/host.nix` defines read-only `configured.host.*` flags derived from existing options: `kind` (desktop/server/wsl/iso/darwin; ISOs set it explicitly), `windowManager` (`"hyprland"` or null), and `isDesktop`, `isServer`, `isWSL`, `isISO`, `isDarwin`, `isLinux`, `isGraphical`, `isHeadless`, `isDev`, `isX86`, `hasPowerProfiles`, `hasNpuServer`, `hasSttServer`, `sttServerUnit`, plus `flakePath` (the checkout used by nh/rebuild). `isDev` defaults to every graphical or WSL host and is the one flag a host may set (downstream hosts set it to false). Use these instead of recomputing platform checks. Home-manager modules and scripts get them as the `host` argument; NixOS/darwin modules read `config.configured.host`. Never derive them from `pkgs` (nixpkgs.nix reads them inside the overlay).

### Auto-imported modules + `configured.*` enable options

`nixos-modules/default.nix` and `home-manager/modules/default.nix` automatically import every sibling `.nix` file and every subdirectory (its `default.nix`). Consequences when adding a module:

1. Create the file — **no import registration needed**.
2. The module **must** gate its config behind a `mkEnableOption` (`options.configured.*`, `options.programs.configured.*`, or `options.services.configured.*`) with `config = mkIf cfg.enable {...}`. Without this it applies unconditionally to all hosts.
3. Enable it per-host in `hosts/<host>/default.nix` (NixOS options) or in `home-manager/home.nix` (home-manager options, keyed off `host.isDesktop` / `host.isDev` / `host.isDarwin` etc.).

### Scripts system

`home-manager/scripts/*.nix` each export an attrset of script derivations. `home-manager/makeScripts.nix` auto-collects them into one fixpoint (duplicate names fail evaluation) and passes it as the `scripts` argument to every home-manager module (via `extraSpecialArgs`). Reference a script as `${scripts.<name>}`; scripts can reference each other through the same `scripts` argument.

Script files also receive `helpers` from `home-manager/scriptLib.nix`: prefer `helpers.mkScript { name; text; runtimeInputs; }` for new scripts (strict bash + build-time shellcheck; `$out` is the script file, so `${scripts.x}` keeps working; `helpers.mkLegacyScript` omits strict bash options while keeping shellcheck), `helpers.playSound "clipboard"` for system sounds, `helpers.clipboard.copy`/`.paste` for the session's clipboard, and `helpers.openUrl` (`open` on Darwin, `xdg-open` on Linux). A few scripts still use `pkgs.writeShellScript` (`screenshot`, `ocr-screenshot`, `waybar-gcal`); when migrating one, audit every `$(…)`, pipeline and `$1` for errexit, pipefail and nounset, and guard what may fail with `|| true`. Embedded Python programs live in sibling subdirectories next to their wrapper `.nix` file (`scripts/hey-computer-proactive/*.py`, `scripts/remarkable-ctl/`, `scripts/rofi-airdrop/`, `scripts/rofi-remarkable/`, alongside `test_*.py` unit tests) and are built with `pkgs.writers.writePython3` so flake8 runs at build time; `makeScripts.nix` only collects top-level `.nix` files.

Logic that several scripts share lives in `helpers` as strings to interpolate into the script text: commands (`waybarSignal "RTMIN+8"`, `menubarSignal 10`, `wakeHeyComputerWatcher`) or blocks of bash functions (`hyprEnv` → `ensure_hypr_env`, `solarTarget` → `solar_target` (the night light curve shared by `nightlight` and the macOS `night-shift-sync`), `hyprLiveInstance`, `keyringState`, `timeGreeting`, `hueBridge`, `captureRegion`, `ddcI2cBus`, `notifyBrightness`, which takes `scripts.nixos-notify`), plus the LG monitor data `lgUltragear` (also read by `modules/hyprland.nix`, respecting `programs.configured.hyprland.lgUltragear.modes`). Reuse them instead of copying a block into another script; the comment above them in `scriptLib.nix` explains the conventions. The helpers `rofi*` and `heyComputer{Menu,Jq,ScheduleJq}` are for the menus of macOS only.

### Menus

Everything that opens a menu (binds, desktop entries, Waybar, tmux, other scripts) calls `scripts.menu [--wait] NAME [ARG…]`; `scripts/menu.nix` lists the names. `--wait` is for callers that need the window to be closed before they go on.

On Linux the menus are in our own shell, [marius-wayland-shell](https://github.com/m4r1vs/marius-wayland-shell) (`programs.configured.wayland-shell`, on by default on every graphical Linux host). `scripts.menu` starts its service if it does not run, and sends a notification if the menu still cannot be opened. search, clipboard, emoji, power, ssh, bluetooth and wifi are built in, and every other one is a program in `programs.wayland-shell.menus` that talks JSON lines with the shell (`docs/PLUGINS.md` there). A script that only needs a choice pipes its rows into `wayland-shell pick`. `Esc` is one step back (from a question, then from a page with a `parent`) and closes the menu on the page it was opened with, so there are no Exit or Back rows, and nothing explains keys.

To add a menu, decide where it belongs: one that is useful to anyone into the repository of the shell, one of hey-computer into the Home Manager module of its repository, and one that depends on this configuration here:

1. `pkgs/menus/src/<name>.rs` (what the menus share is in `src/common`), with a line in `menus!` in `src/lib.rs` and a feature in `Cargo.toml`.
2. `pkgs/menus/tests/<name>.rs`. In `pkgs/menus`, link `shell` to a checkout of the shell, and in its devShell run `cargo test --no-run && test/isolated.sh cargo test --offline`. The tests have no network, home or session, and refuse to run outside of it.
3. `home-manager/modules/menus/<name>.nix` registers it with `menus.rust` under the condition that its bind and desktop entry have too. Its settings name every program and file with its whole path, never a secret. `view` is its first page, which is there before the program is.
4. The name in `scripts/menu.nix`, a bind in `modules/hyprland.nix` and a desktop entry in `modules/xdg.nix`, all through `scripts.menu`.

The menus `airdrop` and `remarkable` are in Python, next to their scripts `rofi-airdrop` and `rofi-remarkable`, with `scripts/shell-menu/shell_menu.py` for the protocol and `scripts/shell-menu/test.sh` for the tests.

macOS has no wayland-shell. There `pkgs.rofi` is DarwinShims, which takes the options of rofi, and `scripts.menu` is `scripts.rofi-launch`. The scripts `rofi-*.nix` are its menus and exist only on Darwin, except the two in Python. A new one needs an arm in `rofi-launch.nix` and an entry in `modules/rofi.nix` (`launcher.json`). Their rows come from `rofi_row` (`helpers.rofiRows`, icons in `rofiIcons`) and are chosen by `info` or index, never by their text.

### Hosts (`flake.nix` + `hosts/`)

- `worknix`, `nixpad`, `desknix` — graphical x86 workstations (Hyprland).
- `virtnix` — aarch64-linux Hyprland desktop running as a VM guest (virtio, plain ext4 root without LUKS); the x86-only hardware parts of `desktop.nix` (fwupd, Steam, libvirt, Bluetooth, …) stay off there.
- `nixner` — x86_64 GCP server (`comin` GitOps; reusable server services live in `nixos-modules/server/`). See [DEPLOYMENT.md](./nixos-modules/server/docs/DEPLOYMENT.md), [BUN-APPS.md](./nixos-modules/server/docs/BUN-APPS.md), and [POSTGRES.md](./nixos-modules/server/docs/POSTGRES.md) for hosting, push-deploy, and PostgreSQL backup runbooks. It also hosts the CouchDB of the Obsidian vault sync (Self-hosted LiveSync); see [LIVESYNC.md](./nixos-modules/server/docs/LIVESYNC.md) for devices, updates (bump `pkgs/livesync-cli` together with the plugin), resets and recovery.
- `brainix` — x86_64 GCP VM (`e2-standard-2`, 2 vCPU) hosting the centralized `hey-computer` server (daemon, bridges, coding sandboxes, Passkey-gated connections dashboard, nightly encrypted backups); see [BRAINIX.md](./nixos-modules/server/docs/BRAINIX.md) for the bring-up, deploy, cutover, and restore runbooks. `comin` follows `deploy-brainix`, which CI moves once the closure is in our cache, so pushing `main` does not make its 2 vCPUs compile. Never push `deploy-brainix` by hand without copying the closure over first.
- `kubenix` — Kubernetes node fleet, generated by `hosts/kubenix/default.nix`. CI does not build it: `comin` on the nodes follows `main` and builds there.
- `winix` — NixOS on WSL. `nixbook` — macOS via nix-darwin (`hosts/darwin/`). `yannix` (the laptop of another user) lives in its own repository, see "Downstream hosts".
- `hosts/nixos.nix` is shared by all NixOS hosts; `hosts/default.nix` + `nixpkgs.nix` are shared by everything including darwin.

### macOS / Darwin (`nixbook`)

`hosts/darwin/` configures macOS via nix-darwin, Homebrew, yabai, and `skhd-zig` (`hosts/darwin/modules/yabai.nix`, mirroring Linux Hyprland keybinds). On Darwin, `nixpkgs.nix` exposes `pkgs.darwin-shims` ([DarwinShims](https://github.com/m4r1vs/DarwinShims), our own native macOS app and CLI, installed as `Nix.app`, also mapped to `pkgs.rofi`, see "Menus"), which `home-manager/modules/darwin-shims.nix` runs as the single `launchd` agent. Other modules only write its config: `rofi.nix` the launcher entries (`~/.config/darwin-shims/launcher.json`, replacing Raycast), `waybar/default.nix` the menu bar items (`menubar.json`) from the Waybar-compatible `sharedModules` (`darwinModules`/`darwinExtraSettings`). Scripts refresh those items with `helpers.menubarSignal`, and call `darwin-shims` for `pick-color`, `lock-screen`, `toggle-display-preset`, `screen-insets` and `set-wallpaper`; `scripts.nixos-notify` passes its `notify-send` arguments to `darwin-shims notify` (Notification Center: `-n nix-mascot-<pose>` is the icon on the left, drawn by a sender app per pose that a configuration profile has to allow once; new poses need an `.icon` in DarwinShims' `Resources/Senders` besides the PNG in `assets/nix-flake`; other `-n`/`-i` images appear on the right, Nerd Font glyphs are dropped, no progress bar for `int:value`) and falls back to AppleScript if that fails. New native macOS code belongs in that repository, not in this one. Scripts shared with Darwin must gate Linux-only tools (`hyprctl`, `wl-clipboard`, Ghostty `--class`, etc.) behind `!host.isDarwin` and use `helpers.clipboard`, `helpers.openUrl`, and `scripts.nixos-notify`.

Modifiers match the Hyprland laptops by position. The built-in keyboard swaps left Option and Command (`activationScripts.keyboard` in `hosts/darwin/default.nix`), so the bottom row reads Ctrl, Fn, SUPER, Alt. Left Command (`lcmd` in skhd) is SUPER and only for OS-wide binds; right Command is the native one. In apps, skhd forwards Ctrl shortcuts as Command (`ctrlAsCmd` in `yabai.nix`), except in the apps listed in `native_ctrl` (terminals, launcher, VMs). macOS hotkeys cannot tell the two Command keys apart, so put them on ctrl+alt+shift+cmd in `symbolic-hotkeys.nix` and let skhd forward `lcmd` to them, as the Space hotkeys do.

macOS ties privacy grants (Accessibility, called "Device Control and Data Access" on 27.2) to a program's signature, and for a bare binary also to its path. `hosts/darwin/modules/code-signing.nix` (`configured.codeSigning`) therefore signs `Nix.app`, `Hey Computer.app` and `yabai` during activation with our own certificate (`secrets/nix-code-signing.age`, decrypted with the host key) and installs them as `/Applications/Nix.app`, `/Applications/Hey Computer.app` and `/usr/local/libexec/yabai`, so the grants survive updates. Start such a program from its `programs.<name>.target`, never from the store, and register new ones there. The scripting addition keeps using yabai's store path, which its sudoers rule pins. skhd-zig is signed by its author and only needs a new grant if that certificate changes.

`scripts.caffeinate` and the darwin-only `scripts.coke-up` (caffeinate plus `pmset disablesleep`, so it also stays awake with the lid closed) drive a launchd job and a sudo rule from `hosts/darwin/modules/caffeinate.nix`. `disablesleep` survives reboots, and the scripts read the state from the system. Never put `caffeinate` on `PATH` there, it would shadow Apple's.

### Downstream hosts

A host can live in its own repository that has this flake as its only input and calls `lib.mkHost` (defined in `flake.nix`). yannix does: a non-developer's laptop that follows `main` through a weekly CI run (`.github/workflows/build-yannix.yml`, called from its repository), so whatever lands on `main` reaches it within about a week. Its owner cannot edit anything here; he overrides from his side. `examples/downstream` is a stand-in with the same shape and is evaluated by `eval-hosts`. The yannix repository is checked out at `~/Projects/linuxpad` (the host is in `host/`), so check there whether a change here breaks it.

That makes these a public interface. Keep them working, or change `examples/downstream` and the downstream repository in the same go:

- the arguments of `lib.mkHost` (`hostname`, `username`, `git`, `theme`, `obsidianVault`, `system`, `modules`, `extraArgs`);
- `configured.host.isDev`, `configured.i3.scaling` and `configured.desktop.windowManagers.{i3,gamescope}.{enable,default}` (accepted and ignored since i3 and gamescope were removed), `configured.laptop.{enable,chargeLimit}`, `configured.limine.secureboot`, `configured.tpmUnlock.{volumeKeyId,resumeOffset}`, the NixOS option `services.configured.auto-upgrade.flake` (the remote root builds upgrades from; while unset, the old passwordless sudo install path stays, with a warning);
- `programs.configured.browser.{default,side,secondaryProfile}`, `programs.configured.hyprland.{startupApps,umlautBinds,maxVolume,powerMenuExit}`, `programs.configured.hyprlock.scaling` (accepted and ignored now that patched hyprlock scales widgets from each output's Wayland scale), `programs.configured.rofi.enable` (does nothing on Linux since rofi was removed there), `services.configured.auto-upgrade.schedule`;
- `configured.nixCache.{enable,netrcSecret}`, `services.configured.auto-upgrade.prebuilt` and the workflow `build-yannix.yml` with the scripts in `ci/` it runs;
- `programs.configured.wayland-shell.enable` and `programs.wayland-shell.menus`, to which a downstream host can add its own menus, and `pkgs.wayland-shell` for its scripts (`wayland-shell pick`);
- the shape of `wayland.windowManager.hyprland.settings` (`bind` entries with `_args`, `monitor`, `window_rule`, `workspace_rule`, `on`) and `programs.waybar.settings.mainBar`, which downstream hosts extend.

When adding something that is about development, work or personal habits (a keybind, a Waybar module, a desktop entry, an autostarted app), gate it behind `host.isDev` or an enable option (e.g. `programs.configured.waybar.webcamMeetingMode` defaults to `host.isDev && host.isDesktop`, `programs.configured.hyprland.gameMode` and the menu `pins` check `host.isDev`, and `programs.configured.airdrop` follows `osConfig.configured.owly.enable`). Likewise, gate `hey-computer` integrations in modules and scripts behind `hasHeyComputer` (`programs.configured.hey-computer.enable`, e.g. in `waybar`, `webcam-privacy`, and `powermode` pausing assistant services in `very-light` mode) so non-assistant and downstream hosts pull no extra dependencies or hooks.

### CI and the Nix cache

Every push to `main` runs `.github/workflows/build.yml`, which builds brainix, nixner and hey-computer's Android app (part of brainix), uploads the results to `nix-cache.niveri.dev` (niks3 on nixner, data in Cloudflare R2) and writes each server's store path to `deploy-brainix`/`deploy-nixner`, the branches `comin` follows. The servers only download that path, about a minute after a small push. A server is therefore only deployed when its build succeeded; check `gh run list` when a deployment does not arrive. A new hey-computer is deployed with `nix flake update hey-computer` and a push here; a push to its own repository starts nothing, but the nightly update deploys what is on its `master`. Hosts opt in with `configured.nixCache.enable` (`hosts/nix-cache.nix`); a downstream host needs a login of its own for it (`configured.nixCache.netrcSecret`), which only yannix has. `rebuild` must never depend on the pipeline: it downloads what the cache has and builds the rest. nixbook's system contains `darwin-shims`, which only builds with the local Xcode, so CI builds just its other packages (`ci/nixbook-packages.sh`). Scripts in `ci/` run on macOS too: bash 3.2 and BSD tools. `workstations.yml` does the same for worknix, desknix and nixbook (`gh workflow run workstations.yml -f host=worknix` to build one now). worknix and desknix install the system named in their deploy branch once a day (`services.configured.auto-upgrade.prebuilt`), without evaluating or building; nixbook builds the rest of its system once CI is done and offers to run `rebuild`; other hosts with auto-upgrade still update `flake.lock` and build themselves. `flake-update.yml` updates `flake.lock` every night and moves it to `main` only after all hosts were built with it. See [NIX-CACHE.md](./nixos-modules/server/docs/NIX-CACHE.md).

### Browser

`home-manager/modules/browser.nix` picks the browsers by role: `programs.configured.browser.default` (opens links, launcher entries, workspace 1) and `.side` (special workspace on F12). Modules and scripts read `programs.configured.browser.resolved` (command, window class, process name, profiles) and never name a browser package themselves.

`home-manager/modules/browser-integration.nix` (enabled by default on `host.isGraphical`) wires `NixConfig-Browser-Extension` (`pkgs.nixos-browser-extension`, exposing `nixos-browser-ctl`) as a native messaging bridge for Zen (Firefox/Gecko `.xpi` + `zenTabs` experiment API on Linux and macOS) and Helium (Chromium `--load-extension`, Linux only). Modules register popup/context-menu commands declaratively under `programs.configured.browser-integration.actions` (e.g. `remarkable.send-article`, `hey-computer.ask` → `scripts.browser-ask-computer`); the menu `pins` (gated on `host.isDev`) switches Zen pinned tabs via `nixos-browser-ctl`, and `hey-computer` uses the bridge for deep browser read-access and ambient active-tab context.

### Hardware settings

What every graphical machine gets lives in `nixos-modules/desktop.nix` (firmware updates, SSD health, earlyoom, NVMe scheduler, btrfs scrub defaults, BBR). What only a battery-powered machine wants lives in `nixos-modules/laptop.nix` behind `configured.laptop.enable` (power-profiles-daemon with UPower, zswap, optional `chargeLimit`), alongside the laptop battery drain sampler in `home-manager/modules/powermode-battery.nix` (systemd user timer running while on battery, writing `~/.local/state/powermode/battery.json` for `menu-powermode`). NetworkManager connectivity checks (`nixos-modules/connectivity-check.nix`, `configured.networking.connectivityCheck`) stay opt-in per host so downstream hosts never phone home unless they enable it. A host file keeps only what is specific to that model (drivers, kernel quirks, face unlock), so a new improvement that is not tied to one model goes into one of the two modules.

### Wake word detection (`npu-dictate`)

`home-manager/modules/npu-dictate.nix` and `nixos-modules/wakeword-secrets.nix` wire always-on `Hey 'Puter` wake word detection (`HybridWakeHead` with 240 ms pre-overlay verification, agenix-encrypted multi-mic ONNX head, and dual per-host speaker voiceprints). See [WAKEWORD.md](./WAKEWORD.md) for false-positive recovery (`wakeword-finetune-fp`), further fine-tuning, multi-host dataset merging, and onboarding new hosts.

### Hey Computer branding

User-facing copy and agent rules follow a single shared vocabulary (defined in `helpers.heyComputerCopy` inside `home-manager/scriptLib.nix`, mirroring `hey-computer/assets/copy.json`):

- **App name:** `Hey Computer` (desktop entries, macOS launcher, Waybar/menu bar tooltips, titles of notifications, Yazi opener, Hyprland toggle bind, Tmux status messages; never `Ask Computer` as an app name and never `Viewer`).
- **AI name:** `Computer` (never `the assistant`, `voice assistant`, `orchestrator`, or `(LLM)`).
- **Prompt action & placeholder:** `Ask Computer` / `Ask Computer…` (always Unicode ellipsis `…`, never ASCII `...`).
- **Canonical labels:** `Conversations` (for chat history), `Projects`, `Schedules`, `Coding`, `Needs your input` / `[needs input]`, and `Pause` / `Resume` / `Delete` for schedules.

### Disk unlock

`nixos-modules/tpm-unlock/default.nix` turns on TPM unlock of `cryptroot` wherever `configured.limine.secureboot` is set, and pins what the initrd trusts before the disk opens: the volume key (`configured.tpmUnlock.volumeKeyId`) and the hibernation resume location (`.resumeOffset`). Both are per-host values read on the machine itself (`read-tpm-unlock-values.sh`); background and procedure in `TPM_HARDENINGS.md`. Its initrd runs a patched systemd (`fixate-header-check.patch`) so the pin also covers the LUKS2 header; the patch has to keep applying to the systemd nixpkgs ships.

### Desktop window manager

Hyprland is the only NixOS window manager. `nixos-modules/desktop.nix` enables `configured.hyprland.enable` directly on the base system when `configured.desktop.windowManagers.hyprland.{enable,default}` are set (no separate NixOS specialisation). The former i3 and gamescope options remain as deprecated no-ops for downstream hosts (gamescope is now Hyprland Game Mode, `programs.configured.hyprland.gameMode`).

### Overlays and custom packages

All overlays live in `nixpkgs.nix`, with custom derivations and app patchers split into `pkgs/` via `callPackage`: own flake-input packages (`golazo`, `nixos-browser-extension`, …), local packages and custom fonts from `assets/fonts/` (`pkgs/fonts.nix`, `pkgs/owly.nix`, …), Darwin platform adaptations (`ghostty-bin`, `darwin-shims`), temporary patches in `patches/` (including `pkgs/hyprlock.nix`) and own forks (`comin`, `swaynotificationcenter` (what ours adds is listed in `pkgs/swaynotificationcenter.nix`), `spotify-player`, `yabai`), and bleeding-edge packages pulled from `nixpkgs_master` via `pkgsMaster`. Prefer adding version overrides in `nixpkgs.nix` rather than in individual modules.

### Theming

`makeTheme.nix` maps primary/secondary color names to hex/RGB; each host picks its pair in `flake.nix` and modules read colors from `systemArgs.theme`. Runtime palette switching (dark/light, per-wallpaper) is handled by the `custom-wallpaper-theme` script writing `~/.theme/palette.json`.

The menus are Material 3 Expressive, as wayland-shell draws them: floating surfaces with shadows and no blur, our background as the neutral colors and the wallpaper's as accents. `scripts.material-theme` writes the colors (matugen, from `palette.json`) of both modes to `~/.theme/theme.json`, which the shell watches.

Waybar has the same look: `home-manager/modules/waybar/style.nix` is its CSS for both modes, with the limits of GTK to know about, and `shapes.py` next to it draws the images (each workspace has a shape with as many corners as its number). `scripts.material-theme` writes their colors to `~/.theme/waybar/{dark,light}`. A new module that belongs to a group needs an entry in one of the lists at the top of `style.nix`.

swaync as well: `home-manager/modules/swaync/style.nix` is its CSS for both modes, with the limits of GTK 4 to know about, and `shapes.py` draws the images. Both `shapes.py` share the geometry in `home-manager/material_shapes.py`. `scripts.material-theme` writes the colors and images to `~/.theme/swaync/{dark,light}`. Every app gets one of eight shapes and an accent color behind its icon, from classes that our swaync fork adds. Track notifications of `spotify_player` and the Spotify client look like the album instead: the fork gives CSS the main color of the cover (`--image-color`, from which `album` in `style.nix` derives the others for each mode) and the cover behind the text (`.image-backdrop`, invisible for all other apps). Another music player only needs its name in `players`. The mascot climbs out of a cookie instead, for the app names `nixos-notify` (the hostname) and `Hey Computer` use, so send system notifications through `scripts.nixos-notify` and never through `notify-send`. Its icons are cut to that cookie already: `assets/nix-flake/notifications/` has one for each pose in `assets/nix-flake/`, rendered by `scripts/nix_flake/notification_icons.py` in the Blender repository, and only swaync sees them (`pkgs/nix-mascot-notification-icons.nix`, in the wrapper of `pkgs/swaynotificationcenter.nix`). A new pose needs both PNGs, and a change of the cookie or of the icon size needs a new render of all.

hyprlock follows the same Material 3 Expressive look (`home-manager/modules/hyprlock/{default.nix,shapes.py}`, sharing `home-manager/material_shapes.py`): crisp wallpaper without blur, a bare `Clock BoldSerif` hero, detached Date tab + Weather leaf, a media card that looks like the Spotify notifications of swaync (`scripts.mpris-hyprlock` + `mpris-hyprlock/render_media.py`; the colors in `ALBUM` there and `album` in `modules/swaync/style.nix` have to stay the same) plus a GPU-animated Pixel-style `wavy-progress` bar that flattens when paused, whose layers (`~/.cache/hyprlock-art/card/{card,cover,badge}.png`, 1×1 transparent PNGs when idle) hyprlock animates one by one when the song changes, a Waybar-scalloped battery panel on laptops (`configured.laptop.enable`), a soft-square user badge sized for the host's username, and a `@primary-container` password pill with a 4-lobe clover lock badge. `scripts.material-theme` writes `colors.conf`, `palette.json` and 3× `resvg`-rasterized PNGs to `~/.theme/hyprlock/{dark,light}` with `current` linking to the active mode (flipped by `scripts.custom-dark-light-theme`). hyprlock itself is patched (`pkgs/hyprlock.nix` lists what the three patches add: `transition = "wave"` for any label or image whose content changes, live output widget scaling, password content offset, animated fail/check fill & font colors, synchronized damped `fail_shake`, reactive `image` `fail_path`/`check_path`, the native `wavy-progress` shader widget, fractional animation speeds, and async-signal-safe `SIGUSR2` via `eventfd`).

### NeoVim

Plugins are managed by lazy.nvim, not nixpkgs; the lazy lockfile is tracked in `home-manager/modules/neovim/nvim/` so plugin updates show up in git.
