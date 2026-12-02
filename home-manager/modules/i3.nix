{
  lib,
  config,
  scripts,
  pkgs,
  osConfig,
  ...
}:
with lib; let
  cfg = config.programs.configured.i3;
  has1Password = osConfig.programs._1password-gui.enable;
  inherit (osConfig.configured.i3) scaling;
  mod = "Mod4";
  terminal = "${pkgs.ghostty}/bin/ghostty";
  npuDictate = getExe config.programs.npu-dictate.package;
in {
  options.programs.configured.i3 = {
    enable = mkEnableOption "Tiling X11 Window Manager";
  };
  config = mkIf cfg.enable {
    programs = {
      autorandr.enable = true;
    };
    services = {
      configured = {
        dunst.enable = true;
        picom.enable = true;
        polybar.enable = true;
        flameshot.enable = true;
      };
    };

    xdg.configFile."greenclip.toml".text = ''
      [greenclip]
        blacklisted_applications = []
        enable_image_support = true
        history_file = "${config.home.homeDirectory}/.cache/greenclip.history"
        image_cache_directory = "${config.home.homeDirectory}/.cache/greenclip"
        max_history_length = 75
        max_selection_size_bytes = 0
        static_history = []
        trim_space_from_selection = true
        use_primary_selection_as_input = false
    '';

    xsession.windowManager.i3 = {
      enable = true;
      config = {
        modifier = mod;
        gaps = {
          bottom = builtins.floor ((8 + 20) * scaling);
          inner = builtins.floor (6 * scaling);
          smartGaps = false;
        };
        bars = [];
        startup =
          [
            {
              command = "${pkgs.autorandr}/bin/autorandr -c";
              always = true;
              notification = false;
            }
            {
              command = "${pkgs.writeShellScript "launch-polybar" ''
                ${pkgs.polybar}/bin/polybar-msg cmd quit || true
                ${pkgs.coreutils}/bin/sleep 2
                export WLAN_INTERFACE="$(${pkgs.iproute2}/bin/ip -o link show | ${pkgs.gawk}/bin/awk -F': ' '$2 ~ /^wl/ { print $2; exit }')"
                if [ -x "${pkgs.xrandr}/bin/xrandr" ]; then
                  for m in $(${pkgs.xrandr}/bin/xrandr --query | ${pkgs.gnugrep}/bin/grep " connected" | ${pkgs.coreutils}/bin/cut -d " " -f1); do
                    MONITOR=$m ${pkgs.polybar}/bin/polybar --reload clock &
                    MONITOR=$m ${pkgs.polybar}/bin/polybar --reload media &
                    MONITOR=$m ${pkgs.polybar}/bin/polybar --reload workspaces &
                    MONITOR=$m ${pkgs.polybar}/bin/polybar --reload sysinfo &
                  done
                else
                  ${pkgs.polybar}/bin/polybar --reload clock &
                  ${pkgs.polybar}/bin/polybar --reload media &
                  ${pkgs.polybar}/bin/polybar --reload workspaces &
                  ${pkgs.polybar}/bin/polybar --reload sysinfo &
                fi
                ${pkgs.polybar}/bin/polybar --reload tray &
              ''}";
              always = true;
              notification = false;
            }
            {
              command = "${pkgs.haskellPackages.greenclip}/bin/greenclip daemon";
              always = false;
              notification = false;
            }
            {
              command = "sleep 1 && ${pkgs.feh}/bin/feh --bg-fill --randomize ${builtins.path {path = ../wallpaper;}}/*";
              always = false;
              notification = false;
            }
            {
              command = "${scripts.brightness-change-notify}";
              always = false;
              notification = false;
            }
            {
              command = "${scripts.volume-change-notify}";
              always = false;
              notification = false;
            }
          ]
          ++ optionals has1Password [
            {
              command = "${pkgs._1password-gui}/bin/1password --silent --ozone-platform-hint=x11";
              always = false;
              notification = false;
            }
          ];
        inherit terminal;
        defaultWorkspace = "workspace number 1";
        window = {
          titlebar = false;
          border = 0;
        };
        floating = {
          titlebar = false;
          border = 0;
        };
        modes = {
          resize = {
            "h" = "resize shrink width 10 px or 10 ppt";
            "j" = "resize grow height 10 px or 10 ppt";
            "k" = "resize shrink height 10 px or 10 ppt";
            "l" = "resize grow width 10 px or 10 ppt";

            "Return" = "mode \"default\"";
            "Escape" = "mode \"default\"";
            "${mod}+r" = "mode \"default\"";
          };
        };
        keybindings = {
          "${mod}+Return" = "exec ${terminal}";
          "${mod}+Shift+Return" = "exec ${pkgs.writeShellScript "rofi-ssh" ''
            ${pkgs.rofi}/bin/rofi -show ssh -theme-str "entry{placeholder:\"SSH into a Remote...\";}element-icon{enabled:false;}icon-current-entry{enabled:false;}inputbar{padding: 0 0 0 42;}window{padding: 38% 42%;}"
          ''}";

          "${mod}+q" = "kill";

          "${mod}+Shift+q" = "exec --no-startup-id ${pkgs.writeShellScript "rofi-power-menu" ''
            ${pkgs.rofi}/bin/rofi -show power-menu -modi power-menu:${scripts.rofi-power-menu} -theme-str "entry {placeholder:\"Power Menu...\";}element-icon{enabled:false;}icon-current-entry{enabled:false;}inputbar{padding: 0 0 0 42;}window{padding: 38% 44%;}"
          ''}";

          "${mod}+d" = "exec --no-startup-id ${pkgs.writeShellScript "rofi-launcher" ''
            ${pkgs.rofi}/bin/rofi -theme-str "entry {placeholder: \"Launch a Program...\";padding: 10 10 0 4;}" -combi-modi search:${scripts.rofi-search},drun -show combi -drun-display-format "{name} [<span weight='regular' size='small'> {generic}</span>]"
          ''}";

          "${mod}+m" = "exec --no-startup-id ${scripts.rofi-launch} emoji";

          "${mod}+Shift+v" = "exec --no-startup-id ${pkgs.writeShellScript "rofi-greenclip" ''
            ${pkgs.rofi}/bin/rofi -modi "clipboard:${pkgs.haskellPackages.greenclip}/bin/greenclip print" -show clipboard -run-command '{cmd}' -theme-str "entry{placeholder:\"Search your Clipboard...\";}element{children:[element-text,element-icon];}inputbar{padding: 0 0 0 0;}"
          ''}";

          "${mod}+space" = "exec --no-startup-id ${scripts.switch-kb-layout}";

          ${
            if has1Password
            then "${mod}+Shift+i"
            else null
          } = "exec --no-startup-id ${pkgs._1password-gui}/bin/1password --quick-access";

          "${mod}+h" = "focus left";
          "${mod}+j" = "focus down";
          "${mod}+k" = "focus up";
          "${mod}+l" = "focus right";

          "${mod}+Shift+d" = "exec --no-startup-id ${pkgs.darkman}/bin/darkman toggle";
          "${mod}+Shift+w" = "exec --no-startup-id ${pkgs.feh}/bin/feh --bg-fill --randomize ${builtins.path {path = ../wallpaper;}}/*";
          "${mod}+Shift+s" = "exec --no-startup-id ${pkgs.flameshot}/bin/flameshot gui";
          "${mod}+Shift+n" = "move workspace to output next";

          "${mod}+Shift+h" = "move left";
          "${mod}+Shift+j" = "move down";
          "${mod}+Shift+k" = "move up";
          "${mod}+Shift+l" = "move right";

          "${mod}+f" = "fullscreen toggle";

          "${mod}+t" = "layout toggle split";

          "${mod}+Shift+space" = "floating toggle";

          "${mod}+Shift+minus" = "move scratchpad";
          "${mod}+minus" = "scratchpad show";

          "${mod}+1" = "workspace number 1";
          "${mod}+2" = "workspace number 2";
          "${mod}+3" = "workspace number 3";
          "${mod}+4" = "workspace number 4";
          "${mod}+5" = "workspace number 5";
          "${mod}+6" = "workspace number 6";
          "${mod}+7" = "workspace number 7";
          "${mod}+8" = "workspace number 8";
          "${mod}+9" = "workspace number 9";
          "${mod}+0" = "workspace number 10";

          "${mod}+Shift+1" = "move container to workspace number 1";
          "${mod}+Shift+2" = "move container to workspace number 2";
          "${mod}+Shift+3" = "move container to workspace number 3";
          "${mod}+Shift+4" = "move container to workspace number 4";
          "${mod}+Shift+5" = "move container to workspace number 5";
          "${mod}+Shift+6" = "move container to workspace number 6";
          "${mod}+Shift+7" = "move container to workspace number 7";
          "${mod}+Shift+8" = "move container to workspace number 8";
          "${mod}+Shift+9" = "move container to workspace number 9";
          "${mod}+Shift+0" = "move container to workspace number 10";

          "${mod}+r" = "mode resize";

          "XF86AudioRaiseVolume" = "exec --no-startup-id ${pkgs.pamixer}/bin/pamixer -i 5";
          "XF86AudioLowerVolume" = "exec --no-startup-id ${pkgs.pamixer}/bin/pamixer -d 5";
          "XF86AudioMute" = "exec --no-startup-id ${pkgs.pamixer}/bin/pamixer -t";
          "XF86AudioMicMute" = "exec --no-startup-id ${pkgs.pamixer}/bin/pamixer --default-source -t";
          "XF86AudioPlay" = "exec --no-startup-id ${pkgs.playerctl}/bin/playerctl play-pause";
          "XF86AudioPause" = "exec --no-startup-id ${pkgs.playerctl}/bin/playerctl play-pause";
          "XF86AudioNext" = "exec --no-startup-id ${pkgs.playerctl}/bin/playerctl next";
          "XF86AudioPrev" = "exec --no-startup-id ${pkgs.playerctl}/bin/playerctl previous";
          "XF86MonBrightnessUp" = "exec --no-startup-id ${pkgs.brightnessctl}/bin/brightnessctl set 5%+";
          "XF86MonBrightnessDown" = "exec --no-startup-id ${pkgs.brightnessctl}/bin/brightnessctl set 5%-";
        };
      };

      /*
      Push-to-talk dictation. Both halves live here rather than in
      `keybindings`, because that attrset cannot express `--release`.
      */
      extraConfig = optionalString config.programs.configured.npu-dictate.enable ''
        bindsym ${mod}+Mod1+v exec --no-startup-id ${npuDictate} start
        bindsym --release ${mod}+Mod1+v exec --no-startup-id ${npuDictate} stop
      '';
    };
  };
}
