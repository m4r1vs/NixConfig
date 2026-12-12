{
  pkgs,
  scripts,
  lib,
  systemArgs,
  config,
  helpers,
  ...
}: let
  toLua = lib.generators.toLua {};
  cfg = config.home-manager.users.${systemArgs.username}.programs.configured.hyprland;
  # What to open is a host's choice: programs.configured.hyprland.startupApps
  apps = lib.filter (app: app.command != null) cfg.startupApps;
  # With the Lua config, `hyprctl dispatch X` evaluates `hl.dispatch(X)`, so the
  # argument must be a Lua dispatcher expression. hyprctl prints Lua errors but
  # still exits 0. It fails only without a Hyprland socket, which must not stop
  # the rest of the startup.
  dispatch = lua: "hyprctl dispatch ${lib.escapeShellArg lua} || true";
  exec = cmd: dispatch "hl.dsp.exec_cmd(${toLua cmd})";
  workspace = ws: dispatch "hl.dsp.focus({ workspace = ${toString ws} })";
  # An app that no window rule recognises is put on its workspace as it starts
  launch = app:
    exec ((lib.optionalString (app.match == null && app.workspace != null) "[workspace ${toString app.workspace} silent] ") + app.command);
  /*
  Every numbered workspace that gets an app is shown once, so that its windows
  are drawn before they are needed. The session ends on the lowest one.
  */
  numbered = lib.unique (lib.sort lib.lessThan (lib.filter builtins.isInt (map (app: app.workspace) apps)));
  stops = lib.drop 1 numbered;
  visit = index: ws: ''
    ${workspace ws}
    sleep ${
      if index == 0 || index == builtins.length stops - 1
      then "2"
      else "1"
    }'';
in {
  hyprland-startup-workspaces = helpers.mkScript {
    name = "hyprland-startup-workspaces";
    runtimeInputs = [pkgs.hyprland pkgs.coreutils];
    text =
      # bash
      ''
        ${helpers.timeGreeting {
          slots = [
            {
              from = 5;
              to = 12;
              text = "Good Morning  ";
            }
            {
              from = 12;
              to = 18;
              text = "Good Afternoon  ";
            }
            {
              from = 18;
              to = 23;
              text = "Good Evening 󰖚 ";
            }
          ];
          night = "Hello, Nightowl 󰖔 ";
        }}
        ${helpers.keyringState}
        notifications_ready() {
          local reply
          reply=$(${pkgs.dbus}/bin/dbus-send --session --print-reply \
            --dest=org.freedesktop.DBus \
            /org/freedesktop/DBus \
            org.freedesktop.DBus.NameHasOwner \
            string:org.freedesktop.Notifications 2>/dev/null || true)
          [[ "$reply" == *"boolean true"* ]]
        }
        WELCOME_STRING=$(time_greeting)

        # Wait until keyring is unlocked to avoid gnome-keyring popup
        until [ "$(keyring_state)" = unlocked ]; do
          if [ -z "''${asked_to_unlock-}" ] && notifications_ready; then
            if ${scripts.nixos-notify} -u critical -n "nix-mascot-at-door" -e -t 0 -h boolean:SWAYNC_NO_SCRIPT:true -h string:synchronous:startup-script "$WELCOME_STRING" "Please unlock the keyring so I can get everything running..."; then
              asked_to_unlock=1
            fi
          fi
          sleep 0.5
        done

        ${scripts.nixos-notify} -u low -e -t 12000 -h string:synchronous:startup-script "$WELCOME_STRING" "Let me get everything running for you..." || true

        ${lib.concatMapStringsSep "\n" launch apps}

        sleep 2
        ${lib.concatStringsSep "\n" (lib.imap0 visit stops)}
        ${lib.optionalString (numbered != []) (workspace (lib.head numbered))}
        ${scripts.nixos-notify} -u low -n "nix-mascot-caffeinated" -e -t 3000 -h string:synchronous:startup-script "You're ready to go 󱓟 " || true

        exit 0
      '';
  };
}
