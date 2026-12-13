{
  pkgs,
  helpers,
  host,
  ...
}: {
  paste-string = helpers.mkScript {
    name = "paste-string";
    text =
      if host.isDarwin
      then ''
        ${pkgs.coreutils}/bin/sleep 0.08
        /usr/bin/osascript -e 'tell application "System Events" to keystroke "v" using command down' >/dev/null 2>&1 || true
      ''
      else ''
        # Wait briefly so a closing layer-shell picker (rofi) returns keyboard focus
        # and the target client receives wl_keyboard::enter + wl_data_device::selection.
        ${pkgs.coreutils}/bin/sleep 0.05
        # Send the paste shortcut directly through Hyprland's seat rather than wtype:
        # wtype 0.5 with modifiers uploads a minimal virtual keymap (mapping keys to
        # evdev keycode 1 / XKB Escape) and destroys it immediately, racing GTK3/Gecko
        # (Zen) with Hyprland's keymap restore so Zen sees Escape instead of Ctrl+V.
        # Fall back to XKB keycode 55 (evdev KEY_V = 47) if a transient virtual
        # keyboard (e.g. wtype umlaut binds) lacks "v" in its keymap (Hyprland#15897).
        paste_lua() {
          local key="$1"
          ${pkgs.hyprland}/bin/hyprctl eval \
            'local w = hl.get_active_window(); local cls = w and ((w.initial_class ~= nil and w.initial_class ~= "" and w.initial_class) or w.class) or ""; local mods = cls:lower():find("ghostty", 1, true) and "CTRL SHIFT" or "CTRL"; hl.dispatch(hl.dsp.send_shortcut({ mods = mods, key = "'"$key"'" }))' \
            >/dev/null 2>&1
        }
        paste_lua v || paste_lua code:55 || true
      '';
  };
}
