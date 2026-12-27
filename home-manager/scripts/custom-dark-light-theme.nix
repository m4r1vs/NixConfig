{
  pkgs,
  helpers,
  lib,
  config,
  host,
  scripts,
  systemArgs,
  ...
}: let
  inherit (systemArgs) theme;
  hmCfg = config.home-manager.users.${systemArgs.username};
  hasSwaync = hmCfg.services.configured.swaync.enable or false;
  darkBgHex = lib.removePrefix "#" theme.backgroundColor;
  lightBgHex = lib.removePrefix "#" theme.backgroundColorLight;
in {
  custom-dark-light-theme = helpers.mkScript {
    name = "custom-dark-light-theme";
    runtimeInputs = [pkgs.coreutils];
    text =
      # bash
      ''
        NOTIFY_TITLE=""
        NOTIFY_STRING=""
        TARGET_MODE=""
        ALWAYS_NOTIFY=0
        SESSION_MODE_FILE="''${XDG_RUNTIME_DIR:-/tmp}/custom-dark-light-theme-mode"
        mkdir -p "$HOME/.theme"
        if [[ "''${1:-}" == "dark" ]]; then
          TARGET_MODE="dark"
          printf 'dark\n' > "$HOME/.theme/mode"
          ${lib.optionalString host.isDesktop ''
          ${pkgs.coreutils}/bin/ln -sfn dark "$HOME/.theme/rofi/m3/current" || true
          ${pkgs.coreutils}/bin/ln -sfn dark "$HOME/.theme/hyprlock/current" || true
        ''}
          ${lib.optionalString hasSwaync ''
          ${pkgs.coreutils}/bin/ln -sfn "$HOME/.theme/swaync/style-dark.css" "$HOME/.config/swaync/style.css" || true
        ''}
          ${lib.optionalString host.isDesktop ''
          HYPRTASKING_BG="0x94${darkBgHex}"
          HYPR_ACTIVE_BORDER="rgba(ffffffcc)"
          HYPR_INACTIVE_BORDER="rgba(ffffff24)"
        ''}
          NOTIFY_TITLE="Dark Mode"
          NOTIFY_STRING="I'm switching to dark mode 󰏒 "
        elif [[ "''${1:-}" == "light" ]]; then
          TARGET_MODE="light"
          printf 'light\n' > "$HOME/.theme/mode"
          ${lib.optionalString host.isDesktop ''
          ${pkgs.coreutils}/bin/ln -sfn light "$HOME/.theme/rofi/m3/current" || true
          ${pkgs.coreutils}/bin/ln -sfn light "$HOME/.theme/hyprlock/current" || true
        ''}
          ${lib.optionalString hasSwaync ''
          ${pkgs.coreutils}/bin/ln -sfn "$HOME/.theme/swaync/style-light.css" "$HOME/.config/swaync/style.css" || true
        ''}
          ${lib.optionalString host.isDesktop ''
          HYPRTASKING_BG="0xa8${lightBgHex}"
          HYPR_ACTIVE_BORDER="rgba(${darkBgHex}99)"
          HYPR_INACTIVE_BORDER="rgba(${darkBgHex}22)"
        ''}
          NOTIFY_TITLE="Light Mode"
          NOTIFY_STRING="Let there be light 󰓠 "
        ${lib.optionalString host.isDarwin ''
          elif [[ "''${1:-}" == "toggle" ]]; then
            /usr/bin/osascript -e 'tell application "System Events" to tell appearance preferences to set dark mode to not dark mode'
            ALWAYS_NOTIFY=1
            if [[ "$(/usr/bin/defaults read -g AppleInterfaceStyle 2>/dev/null || true)" == "Dark" ]]; then
              TARGET_MODE="dark"
              printf 'dark\n' > "$HOME/.theme/mode"
              NOTIFY_TITLE="Dark Mode"
              NOTIFY_STRING="I'm switching to dark mode 󰏒 "
            else
              TARGET_MODE="light"
              printf 'light\n' > "$HOME/.theme/mode"
              NOTIFY_TITLE="Light Mode"
              NOTIFY_STRING="Let there be light 󰓠 "
            fi
        ''}
        else
          ${scripts.nixos-notify} -n nix-mascot-confused -e "scripts/custom-dark-light-theme" "Please provide 'light' or 'dark' as an argument." || true
        fi
        ${lib.optionalString host.isDesktop ''
          if [[ -n "''${HYPRTASKING_BG-}" ]]; then
            ${pkgs.hyprland}/bin/hyprctl eval "hl.config({ general = { col = { active_border = \"$HYPR_ACTIVE_BORDER\", inactive_border = \"$HYPR_INACTIVE_BORDER\" } } }); if hl.get_config(\"plugin.hyprtasking.bg_color\") ~= nil then hl.config({ plugin = { hyprtasking = { bg_color = $HYPRTASKING_BG } } }) end" >/dev/null 2>&1 || true
          fi
        ''}
        ${lib.optionalString hasSwaync ''
          ${pkgs.swaynotificationcenter}/bin/swaync-client -rs >/dev/null 2>&1 || true
        ''}
        ${lib.optionalString host.isDesktop ''
          if [[ -d "''${XDG_RUNTIME_DIR:-/tmp}/hyprlock-mpris" ]]; then
            ${scripts.mpris-hyprlock} --write-cache "''${XDG_RUNTIME_DIR:-/tmp}/hyprlock-mpris" >/dev/null 2>&1 || true
          fi
        ''}
        PREV_SESSION_MODE=""
        if [[ -r "$SESSION_MODE_FILE" ]]; then
          IFS= read -r PREV_SESSION_MODE < "$SESSION_MODE_FILE" || true
        fi
        if [[ -n "$TARGET_MODE" ]]; then
          printf '%s\n' "$TARGET_MODE" > "$SESSION_MODE_FILE"
        fi
        if [[ -n "$NOTIFY_STRING" ]]; then
          if [[ "$ALWAYS_NOTIFY" -eq 1 ]] || { [[ -n "$PREV_SESSION_MODE" ]] && [[ "$PREV_SESSION_MODE" != "$TARGET_MODE" ]]; }; then
            ${scripts.nixos-notify} -u low -n nix-mascot-with-lantern -e -t 4000 -h string:synchronous:dark-light-theme "$NOTIFY_TITLE" "$NOTIFY_STRING" || true
          fi
        fi
      '';
  };
}
