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
        class=$(${pkgs.hyprland}/bin/hyprctl -j activewindow | ${pkgs.jq}/bin/jq -r '.initialClass' || true)
        if [[ "$class" != *ghostty* ]]; then
          ${pkgs.hyprland}/bin/hyprctl dispatch 'hl.dsp.exec_cmd("${pkgs.wtype}/bin/wtype -M ctrl V -m ctrl")'
        else
          ${pkgs.hyprland}/bin/hyprctl dispatch 'hl.dsp.exec_cmd("${pkgs.wtype}/bin/wtype -M ctrl -M shift V -m ctrl -m shift")'
        fi
      '';
  };
}
