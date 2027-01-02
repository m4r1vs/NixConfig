{
  host,
  lib,
  config,
  scripts,
  pkgs,
  osConfig,
  systemArgs,
  ...
}:
with lib; let
  cfg = config.programs.configured.hyprland;
  browsersCfg = config.programs.configured.browser;
  browsers = browsersCfg.resolved;
  browser = browsers.default;
  sideBrowser = browsers.side;
  inherit (browsersCfg) secondaryWorkspace;
  defaultBrowserApp =
    findFirst
    (app: app.match != null && (app.match.initial_class or "") == "^(${browser.windowClass})$" && isInt app.workspace)
    null
    cfg.startupApps;
  pinSecondaryBrowser = browsersCfg.secondaryProfile && browser.supportsProfiles && secondaryWorkspace != null && defaultBrowserApp != null;
  npuDictate = lib.getExe config.programs.npu-dictate.package;
  hasHeyComputer = config.programs.configured.hey-computer.enable;
  hcCopy =
    (import ../scriptLib.nix {
      inherit pkgs;
      config = osConfig;
    }).heyComputerCopy;
  heyComputer = lib.getExe config.programs.hey-computer.package;
  toggleWakeword = pkgs.writeShellScript "toggle-wakeword" ''
    set -euo pipefail
    ${npuDictate} wake toggle >/dev/null 2>&1 || true
    state=$(${npuDictate} wake status 2>/dev/null || printf 'disabled')
    case "$state" in
      armed | listening | thinking | speaking | followup)
        label="on"
        icon="nix-mascot-with-microphone"
        ;;
      muted)
        label="muted"
        icon="nix-mascot-muted"
        ;;
      paused_mic_busy)
        label="paused, the microphone is in use"
        icon="nix-mascot-with-microphone"
        ;;
      *)
        label="off"
        icon="nix-mascot-muted"
        ;;
    esac
    ${heyComputer} notify --urgency low --icon "$icon" "Wake word $label" || true
    ${pkgs.procps}/bin/pkill -USR1 -f 'waybar-hey-computer watch' 2>/dev/null || true
  '';
  lgUltragear = import ../lgUltragear.nix {
    inherit lib;
    inherit (cfg.lgUltragear) modes;
  };
  zoomedOut = import ../zoomedOut.nix;
  scratchpads = import ../scratchpads.nix;
  # pamixer stops at 100% unless it is told to boost
  boost = cfg.maxVolume > 100;
  volumeUp = "${pkgs.pamixer}/bin/pamixer ${optionalString boost "--allow-boost --set-limit ${toString cfg.maxVolume} "}-i 5";
  volumeDown = "${pkgs.pamixer}/bin/pamixer ${optionalString boost "--allow-boost "}-d 5";
  has1Password = osConfig.programs._1password-gui.enable;
  hasStartupApps = any (app: app.command != null) cfg.startupApps;
  # Startup apps that a window rule recognises stay on their workspace for good
  pinnedApps = let
    numberedFirst = a: b: isInt a.workspace && (!isInt b.workspace || a.workspace < b.workspace);
  in
    sort numberedFirst (filter (app: app.match != null && app.workspace != null) cfg.startupApps);

  inherit (lib.generators) mkLuaInline;
  toLua = lib.generators.toLua {};
  inherit (systemArgs) theme;
  darkBgHex = lib.removePrefix "#" theme.backgroundColor;
  lightBgHex = lib.removePrefix "#" theme.backgroundColorLight;

  mkBind = keys: description: action: opts: {
    _args = [
      keys
      (mkLuaInline action)
      (opts // {inherit description;})
    ];
  };

  bindd = keys: description: action: mkBind keys description action {};
  bindde = keys: description: action: mkBind keys description action {repeating = true;};
  binddle = keys: description: action:
    mkBind keys description action {
      locked = true;
      repeating = true;
    };
  binddrint = keys: description: action:
    mkBind keys description action {
      release = true;
      ignore_mods = true;
      non_consuming = true;
      transparent = true;
    };
  exec = cmd: "hl.dsp.exec_cmd(${toLua cmd})";
  menu = name: exec "${scripts.menu} ${name}";
  moveOrTile = dir: x: y: ''
    function()
      local w = hl.get_active_window()
      if w ~= nil and w.floating then
        hl.dispatch(hl.dsp.window.move({ x = ${toString x}, y = ${toString y}, relative = true }))
      else
        hl.dispatch(hl.dsp.window.move({ direction = ${toLua dir} }))
      end
    end'';
  # fullscreen_state has no "keep current" client mode, so pass the window's current one
  toggleFakeFullscreen = ''
    function()
      local w = hl.get_active_window()
      if w ~= nil then
        hl.dispatch(hl.dsp.window.fullscreen_state({ internal = 2, client = w.fullscreen_client, action = "toggle" }))
      end
    end'';
  toggleWorkspaceFloating = ''
    function()
      local ws = hl.get_active_workspace()
      if ws ~= nil then
        local action = #hl.get_windows({ workspace = ws, floating = false }) > 0 and "enable" or "disable"
        for _, w in ipairs(hl.get_windows({ workspace = ws })) do
          hl.dispatch(hl.dsp.window.float({ window = w, action = action }))
        end
      end
    end'';
  toggleHeyComputerViewer = ''
    function()
      local special_name = "hey_computer"
      local special_ws = "special:" .. special_name
      local active_ws = hl.get_active_workspace()
      local active_special = hl.get_active_special_workspace()
      local special_visible = active_special ~= nil and active_special.name == special_ws
      local viewers = {}
      local stray = {}
      local stray_on_active = false
      for _, w in ipairs(hl.get_windows()) do
        if
          w.initial_class == "hey_computer.answer"
          or w.class == "hey_computer.answer"
          or w.initial_class == "hey_computer.editor"
          or w.class == "hey_computer.editor"
        then
          table.insert(viewers, w)
          if w.workspace == nil or w.workspace.name ~= special_ws then
            table.insert(stray, w)
            if active_ws ~= nil and w.workspace ~= nil and w.workspace.id == active_ws.id then
              stray_on_active = true
            end
          end
        end
      end
      if #viewers == 0 then
        hl.exec_cmd(${toLua ''${pkgs.procps}/bin/pgrep -u "$(id -u)" -f '^([^[:space:]]*/)?[h]ey-computer-viewer([[:space:]]|$)' >/dev/null || ${heyComputer} view''})
        return
      end
      for _, w in ipairs(stray) do
        hl.dispatch(hl.dsp.window.move({ window = w, workspace = special_ws, follow = false }))
      end
      if special_visible or not stray_on_active then
        hl.dispatch(hl.dsp.workspace.toggle_special(special_name))
      end
    end'';
in {
  options.programs.configured.hyprland = {
    enable = mkEnableOption "Tiling Wayland Window Manager";
    startupApps = mkOption {
      type = types.listOf (types.submodule {
        options = {
          command = mkOption {
            type = types.nullOr types.str;
            default = null;
            description = "What to start at login. Null starts nothing and only keeps matching windows on the workspace.";
          };
          workspace = mkOption {
            type = types.nullOr (types.either types.int types.str);
            default = null;
            example = "name:0-obsidian";
            description = "The workspace the app opens on: a number, or a name such as name:0-obsidian or special:music. A name cannot be just a number, Hyprland rejects name:0.";
          };
          match = mkOption {
            type = types.nullOr (types.attrsOf types.str);
            default = null;
            example = {initial_class = "^(signal)$";};
            description = "How to recognise the app's windows (the match of a window rule). With it they always open on the workspace, not only at login.";
          };
          darwin = mkOption {
            type = types.nullOr (types.submodule {
              options = {
                app = mkOption {
                  type = types.str;
                  example = "^Signal$";
                  description = "A regex for the app name yabai reports. Its windows always open on the Space of the same number as `workspace`.";
                };
                bundle = mkOption {
                  type = types.nullOr types.str;
                  default = null;
                  example = "/Applications/Signal.app";
                  description = "The app bundle opened in the background at login: an absolute path, or a name inside home-manager's apps directory. Null starts nothing.";
                };
              };
            });
            default = null;
            description = "The same app on macOS (nixbook), where yabai pins it to a Space and a launchd agent starts it. Null leaves it alone there.";
          };
        };
      });
      default = [
        {
          command = "${getExe pkgs.signal-desktop} --ozone-platform-hint=auto";
          workspace = 9;
          match.initial_class = "^(signal)$";
          darwin = {
            app = "^Signal$";
            bundle = "/Applications/Signal.app";
          };
        }
        {
          command = "${getExe pkgs.whatsapp-electron} --ozone-platform-hint=auto";
          workspace = 9;
          match.initial_title = "^(WhatsApp Electron)(.*)$";
          darwin = {
            # The Mac App Store build prefixes its name with an invisible U+200E
            app = "WhatsApp$";
            bundle = "/Applications/WhatsApp.app";
          };
        }
        (let
          startSlack = systemArgs.useWorkProfileByDefault;
        in {
          # Started on the work machine only, kept on its workspace everywhere
          command =
            if startSlack
            then getExe pkgs.slack
            else null;
          workspace = 4;
          match.initial_class = "^(slack)$";
          darwin = {
            app = "^Slack$";
            bundle =
              if startSlack
              then "/Applications/Slack.app"
              else null;
          };
        })
        {
          command = "${getExe pkgs.obsidian} --ozone-platform-hint=auto";
          workspace = 3;
          match.initial_class = "^(md.obsidian.Obsidian)$";
          darwin = {
            app = "^Obsidian$";
            bundle = "Obsidian.app";
          };
        }
        {
          # Not started at login; kept on workspace 6 when opened manually
          command = null;
          workspace = 6;
          match.initial_class = "^(spotify)$";
          darwin.app = "^Spotify$";
        }
        {
          # Started hidden in special:spotify_player via its window rule below
          command =
            if config.programs.configured.spotify-player.enable
            then "${scripts.spotify-player-launch}"
            else null;
        }
        {
          command = getExe pkgs.ghostty;
          workspace = 2;
          match.initial_class = "^(ghostty.default)$";
          darwin = {
            app = "^Ghostty$";
            bundle = "Ghostty.app";
          };
        }
        {
          command = concatStringsSep " " ([browser.exe] ++ optional browser.supportsProfiles "--profile-directory=Default" ++ browser.args);
          workspace = 1;
          match =
            {
              initial_class = "^(${browser.windowClass})$";
            }
            // optionalAttrs (browser.name == "zen") {
              initial_title = "^(Zen Browser)";
            };
          inherit (browser) darwin;
        }
      ];
      description = ''
        The apps that hyprland-startup-workspaces opens at login, in this
        order. A host that sets this replaces the whole list; an empty list
        skips the startup script.
      '';
    };
    umlautBinds = mkOption {
      type = types.bool;
      default = true;
      description = ''
        Add a third level to the US layout, reached with Right Alt (AltGr) or,
        where the laptop reports it, Fn: ö ä ü ß on ; ' [ - (capitals with
        Shift), arrows on h j k l, a backtick on f, an em dash on d and € on 5.
        Turn off on a German layout.
      '';
    };
    maxVolume = mkOption {
      type = types.ints.between 100 150;
      default = 100;
      description = "How far the volume keys and the Waybar scroll wheel may raise the volume, in percent.";
    };
    powerMenuExit = mkEnableOption "a power menu entry that ends the Hyprland session and returns to the login screen";
    zoomedOut.auto = mkOption {
      type = types.bool;
      default = host.isDev;
      description = ''
        Zoom out every workspace on a display at least 2560 logical px wide
        and workspaces 4 to 8 on other displays (see home-manager/zoomedOut.nix).
        Without it, workspaces only zoom out with SUPER+G.
      '';
    };
    hyprtasking = {
      enable = mkOption {
        type = types.bool;
        default = true;
        description = "Enable macOS Mission Control-style workspace overview via Hyprtasking (3-finger swipe up/down).";
      };
    };
    gameMode = {
      enable = mkEnableOption "Hyprland Game Mode (low-overhead visuals, DND, idle inhibit, power profile)";
      notifyOnControllerConnect = mkOption {
        type = types.bool;
        default = true;
        description = "Show a desktop notification (with an action to enable Game Mode) when a game controller connects.";
      };
      autoTriggerOnXboxController = mkOption {
        type = types.bool;
        default = false;
        description = "Automatically toggle Game Mode when an Xbox controller connects or disconnects.";
      };
      launchSteamBigPicture = mkOption {
        type = types.bool;
        default = true;
        description = "Immediately launch Steam Big Picture when Game Mode is enabled.";
      };
      lgDualMode = mkOption {
        type = types.bool;
        default = true;
        description = "Switch a connected LG 27GM950B-B to 1440p@330Hz Dual Mode in Game Mode and back to 5K on exit.";
      };
      fpsOverlay = mkOption {
        type = types.bool;
        default = true;
        description = "Toggle the MangoHud FPS counter overlay on in Game Mode and hidden (no_display) on exit.";
      };
    };
    lgUltragear = {
      modes = {
        sdr = mkOption {
          type = types.str;
          default = "5120x2880@144.05";
          description = "Hyprland monitor mode for the external LG 27GM950B-B in SDR (sRGB / Display P3).";
        };
        hdr = mkOption {
          type = types.str;
          default = "5120x2880@60.02";
          description = "Hyprland monitor mode for the external LG 27GM950B-B in HDR.";
        };
      };
    };
    externalBrightnessSync = {
      sdrMonitors = mkOption {
        type = types.listOf types.str;
        default = [];
        example = ["LG Electronics 27GL850 912NTVSCD959"];
        description = ''
          Additional external monitor descriptions (exact match against
          `hyprctl monitors -j` `.description`) whose DDC/CI brightness
          (VCP 0x10) is synced with the laptop backlight and brightness keys
          alongside the built-in LG 27GM950B-B hybrid HDR/SDR support.
        '';
      };
      syncAllExternal = mkOption {
        type = types.bool;
        default = false;
        description = ''
          Sync DDC/CI brightness (VCP 0x10) on every connected external
          non-eDP/non-Virtual/non-HEADLESS monitor with a writable /dev/i2c-*
          bus, even if not listed in sdrMonitors.
        '';
      };
    };
  };
  config = mkIf cfg.enable {
    services.configured = {
      cliphist.enable = true;
      hypridle.enable = true;
      hyprsunset.enable = mkDefault true;
      swaync.enable = true;
    };
    systemd.user.services = {
      volume-change-notify = {
        Unit = {
          Description = "Notify on default audio sink volume changes";
          PartOf = ["graphical-session.target"];
          After = ["graphical-session.target" "pipewire-pulse.service" "swaync.service"];
        };
        Service = {
          ExecStart = "${scripts.volume-change-notify}";
          Restart = "on-failure";
          RestartSec = 2;
        };
        Install.WantedBy = ["graphical-session.target"];
      };
      brightness-change-notify = {
        Unit = {
          Description = "Notify on screen backlight brightness changes";
          PartOf = ["graphical-session.target"];
          After = ["graphical-session.target" "swaync.service"];
          # Skipped on desktops without a kernel backlight interface
          ConditionPathExistsGlob = "/sys/class/backlight/*";
        };
        Service = {
          ExecStart = "${scripts.brightness-change-notify}";
          Restart = "on-failure";
          RestartSec = 2;
        };
        Install.WantedBy = ["graphical-session.target"];
      };
      controller-watch = mkIf (cfg.gameMode.enable && (cfg.gameMode.notifyOnControllerConnect || cfg.gameMode.autoTriggerOnXboxController)) {
        Unit = {
          Description = "Notify on game controller connect (and optionally toggle Hyprland Game Mode)";
          PartOf = ["graphical-session.target"];
          After = ["graphical-session.target" "swaync.service"];
        };
        Service = {
          ExecStart = "${scripts.controller-watch}";
          Restart = "on-failure";
          RestartSec = 2;
        };
        Install.WantedBy = ["graphical-session.target"];
      };
    };
    /*
    Swallowing (misc.enable_swallow below) only finds a terminal that is a
    parent process of the new window, which it is not inside tmux. These take
    the place of the real programs on PATH and cover the terminal instead
    */
    home.packages = let
      overlaid = class: program:
        hiPrio (pkgs.writeShellScriptBin (baseNameOf program) ''exec ${scripts.terminal-overlay} ${class} ${program} "$@"'');
    in
      [
        (overlaid "mpv" "${config.programs.mpv.finalPackage}/bin/mpv")
        (overlaid "org.pwmt.zathura" "${pkgs.zathura}/bin/zathura")
      ]
      ++ lib.optionals cfg.gameMode.enable [
        (pkgs.writeShellScriptBin "game-mode" ''exec ${scripts.game-mode} "$@"'')
      ]
      ++ lib.optionals (cfg.gameMode.enable && cfg.gameMode.fpsOverlay) [
        pkgs.mangohud
      ];
    home.activation.initMangoHudGameMode = mkIf (cfg.gameMode.enable && cfg.gameMode.fpsOverlay) (
      lib.hm.dag.entryAfter ["writeBoundary"] ''
        run ${scripts.game-mode} sync-mangohud
      ''
    );
    wayland.windowManager.hyprland = {
      configType = "lua";
      enable = true;
      settings = {
        env = map (pair: {_args = pair;}) (
          [
            ["QT_WAYLAND_DISABLE_WINDOWDECORATION" "1"]
          ]
          ++ lib.optionals osConfig.configured.nvidia.enable [
            ["LIBVA_DRIVER_NAME" "nvidia"]
            ["GBM_BACKEND" "nvidia-drm"]
            ["__GLX_VENDOR_LIBRARY_NAME" "nvidia"]
            ["__NV_PRIME_RENDER_OFFLOAD" "1"]
            ["__GL_GSYNC_ALLOWED" "1"]
            ["__GL_VRR_ALLOWED" "1"]
            ["WLR_DRM_NO_ATOMIC" "1"]
            ["__VK_LAYER_NV_optimus" "NVIDIA_only"]
            ["NVD_BACKEND" "direct"]
          ]
          # AMD graphics; libva finds the Intel driver by itself
          ++ lib.optionals (!osConfig.configured.nvidia.enable && host.isX86 && builtins.elem "kvm-amd" osConfig.boot.kernelModules) [
            ["LIBVA_DRIVER_NAME" "radeonsi"]
          ]
        );
        curve = [
          {
            _args = [
              "smooth"
              {
                type = "bezier";
                points = [
                  [0.05 0.9]
                  [0.1 1]
                ];
              }
            ];
          }
        ];
        animation = [
          {
            leaf = "windows";
            enabled = true;
            speed = 2;
            bezier = "smooth";
            style = "popin 75%";
          }
          {
            leaf = "windowsIn";
            enabled = true;
            speed = 2;
            bezier = "smooth";
            style = "popin 75%";
          }
          {
            leaf = "windowsOut";
            enabled = true;
            speed = 2;
            bezier = "smooth";
            style = "popin 75%";
          }
          {
            leaf = "windowsMove";
            enabled = true;
            speed = 2;
            bezier = "smooth";
            style = "slide";
          }
          {
            leaf = "layers";
            enabled = true;
            speed = 3.3;
            bezier = "smooth";
            style = "fade";
          }
          {
            leaf = "fade";
            enabled = true;
            speed = 3.3;
            bezier = "smooth";
          }
          {
            leaf = "workspaces";
            enabled = true;
            speed = 2;
            bezier = "smooth";
            style = "slide";
          }
          {
            leaf = "specialWorkspace";
            enabled = true;
            speed = 2.5;
            bezier = "smooth";
            style = "slidefadevert 6%";
          }
        ];
        config = {
          cursor =
            {
              inactive_timeout = 3;
              use_cpu_buffer =
                if osConfig.configured.nvidia.enable
                then 1
                else 0;
            }
            # Zoomed view moves continuously with the pointer (macOS "Continuously with Pointer")
            // lib.optionalAttrs host.isDev {
              zoom_detached_camera = false;
              zoom_rigid = false;
            };
          input = {
            kb_layout = "us";
            # umlauts:* come from hyprland-umlauts.nix
            kb_options = concatStringsSep "," (["caps:escape"] ++ optionals cfg.umlautBinds ["lv3:ralt_switch" "umlauts:keys" "umlauts:fn_switch"]);
            touchpad = {
              natural_scroll = true;
              scroll_factor = 0.2;
            };
            follow_mouse = 1;
            sensitivity = 0.2;
            force_no_accel = false;
            accel_profile = "adaptive";
            numlock_by_default = true;
          };
          misc = {
            vrr = 1;
            disable_hyprland_logo = true;
            animate_manual_resizes = true;
            enable_swallow = true;
            swallow_regex =
              if config.programs.configured.hey-computer.enable
              then "^(ghostty\\..+|hey_computer\\.answer)$"
              else "^ghostty\\.(.+)$";
            disable_splash_rendering = true;
            initial_workspace_tracking = 0;
            # Lets hypridle's lock command start hyprlock again after a crash
            allow_session_lock_restore = true;
            force_default_wallpaper = 0;
            bell_sound = "none";
          };
          render = {
            direct_scanout = 2;
            # 32-bit SDR buffers halve 5K framebuffer memory & bandwidth; toggle-hdr sets 2 for HDR
            use_fp16 = 0;
            ctm_animation =
              if osConfig.configured.nvidia.enable
              then 0
              else 1;
          };
          xwayland = {
            force_zero_scaling = true;
          };
          opengl = {
            nvidia_anti_flicker = false;
          };
          general = {
            border_size = 0;
            # Used by Hyprtasking workspace tiles (regular windows stay borderless)
            col = {
              active_border = "rgba(ffffffcc)";
              inactive_border = "rgba(ffffff24)";
            };
            gaps_in = 4;
            gaps_out = 8;
            allow_tearing = true;
            layout = "dwindle";
          };
          ecosystem = {
            no_update_news = true;
          };
          dwindle = {
            preserve_split = true;
          };
          scrolling = {
            column_width = 0.5;
            fullscreen_on_one_column = false;
            focus_fit_method = 0; # center active column
            follow_focus = 1; # focus may move tape; clicks always move tape
          };
          decoration = {
            rounding = 6;
            rounding_power = 4;
            dim_inactive = true;
            dim_strength = 0.06;
            inactive_opacity = 0.96;
            dim_special = 0.2;
            dim_around = 0.2;
            shadow = {
              enabled = true;
              range = 24;
              scale = 0.99;
              offset = "0 3";
              render_power = 3;
              color = "0x90000000";
              color_inactive = "0x62000000";
            };
            blur = {
              special = true;
              enabled = true;
              size = 4;
              vibrancy = 0.25;
              passes = 2;
              new_optimizations = true;
              ignore_opacity = true;
              xray = false;
            };
          };
          animations = {
            enabled = true;
          };
          binds = {
            movefocus_cycles_fullscreen = false;
          };
          gestures = {
            # Swipes skip empty workspaces and stop at the last occupied one.
            # Hyprtasking turns all three on while its overview is open, so there
            # swipes step through every workspace including empty ones.
            workspace_swipe_use_r = false;
            workspace_swipe_create_new = false;
            workspace_swipe_forever = false;
          };
        };
        layer_rule = [
          {
            match.namespace = "keypress-visualizer";
            order = 1;
            blur = true;
            ignore_alpha = 0.69;
          }
          {
            match.namespace = "hyprpicker"; # Top Layer
            order = 2;
            no_anim = true;
          }
          {
            match.namespace = "swaync-notification-window";
            order = 3;
            above_lock = 1;
          }
          {
            match.namespace = "wayland-shell-picker";
            order = 4;
          }
          {
            match.namespace = "waybar";
            order = 5;
          }
          {
            match.namespace = "swaync-control-center"; # Bottom Layer
            order = 6;
            dim_around = true;
          }
          {
            match.namespace = "hey-computer";
            order = 7;
            no_anim = true;
          }
        ];
        gesture = [
          {
            fingers = 5;
            direction = "swipe";
            action = "move";
          }
          {
            fingers = 4;
            direction = "swipe";
            action = "resize";
          }
          {
            fingers = 3;
            direction = "horizontal";
            action = "workspace";
          }
          {
            fingers = 3;
            direction = "pinch";
            action = "fullscreen";
          }
        ];
        window_rule =
          [
            {
              match = {
                class = "^()$";
                title = "^()$";
              };
              no_blur = true;
            }
          ]
          ++ map (app: {inherit (app) match workspace;}) pinnedApps
          ++ optionals (browser.name == "zen") [
            {
              match = {
                initial_class = "^(${browser.windowClass})$";
                initial_title = "^(Little Zen)$";
              };
              float = true;
              size = "1400 950";
              center = true;
            }
          ]
          ++ [
            {
              match.initial_class = "^(ghostty.yazi)$";
              float = true;
              size = "1400 700";
            }
          ]
          # Scratchpads and popups on their own special workspaces, sized per
          # display by home-manager/scratchpads.nix
          ++ map (name: {
            match.initial_class = "^(ghostty.${name})$";
            workspace = "special:${name}";
          }) ["fastfetch" "weather" "asciiquarium" "astroterm"]
          ++ [
            {
              match.initial_class = "^(ghostty.yazi_scratchpad)$";
              workspace = "special:yazi silent";
            }
            {
              match.initial_class = "^(ghostty.spotify_player)$";
              workspace = "special:spotify_player silent";
            }
          ]
          # hey-computer's answer viewer (hey-computer-viewer, app_id =
          # hey_computer.answer): lives on its own special workspace using
          # Hyprland's native `scrolling` layout (centered 50% columns,
          # independently resizable) so SUPER+CTRL+a hides/reveals viewers
          # without interrupting streaming.
          ++ optionals config.programs.configured.hey-computer.enable [
            {
              match.initial_class = "^(hey_computer\\.answer)$";
              workspace = "special:hey_computer";
            }
          ]
          ++ optionals (sideBrowser != null) [
            {
              match.initial_class = "^(${sideBrowser.windowClass})$";
              workspace = "special:${sideBrowser.name} silent";
            }
          ]
          ++ optionals cfg.gameMode.enable [
            {
              match.initial_title = "^(Steam Big Picture Mode)$";
              fullscreen = true;
              immediate = true;
            }
          ];
        monitor = [
          {
            output = "eDP-1"; # Internal
            mode = "2880x1800@120.00";
            position = "0x0";
            scale = 1.5;
          }
          {
            output = "Virtual-1"; # For Extending Screen wirelessly
            mode = "3024x1890@60.00";
            position = "0x0";
            scale = 1.5;
          }
          {
            output = "desc:Samsung Electric Company LS27D70xE HK2YA02261"; # External Office Meetovo
            mode = "3840x2160@60.00";
            position = "auto-up";
            scale = 1.5;
          }
          (lgUltragear.settings
            // {
              inherit (lgUltragear) output; # External LG at home (27GM950B-B)
              mode = lgUltragear.modes.sdr;
              cm = "srgb";
            })
          {
            output = ""; # Everything Else Auto
            mode = "highres";
            position = "auto-up";
            scale = 1;
          }
        ];
        on = [
          {
            _args = [
              "hyprland.start"
              (mkLuaInline ''
                function()
                  hl.exec_cmd(${toLua "${scripts.sync-xwayland-dpi}"})
                  ${optionalString has1Password "hl.exec_cmd(${toLua "${pkgs._1password-gui}/bin/1password --silent"})"}
                  ${optionalString hasStartupApps "hl.exec_cmd(${toLua "${scripts.hyprland-startup-workspaces}"})"}
                  hl.exec_cmd(${toLua "${scripts.firmware-update-check}"})
                  ${optionalString host.hasPowerProfiles "hl.exec_cmd(${toLua "${scripts.powermode} apply"})"}
                  ${optionalString (osConfig.hardware.i2c.enable or false) "hl.exec_cmd(${toLua "${scripts.sync-external-brightness} --force --debounce"})"}
                  hl.exec_cmd("hyprctl setcursor Bibata-Modern-Ice 20")
                end'')
            ];
          }
          {
            _args = [
              "monitor.added"
              (mkLuaInline ''
                function()
                  hl.exec_cmd(${toLua "${scripts.sync-xwayland-dpi}"})
                  ${optionalString (osConfig.hardware.i2c.enable or false) "hl.exec_cmd(${toLua "${scripts.sync-external-brightness} --force --debounce"})"}
                  ${optionalString config.services.configured.hyprsunset.enable "hl.exec_cmd(${toLua "${scripts.nightlight} sync"})"}
                end'')
            ];
          }
          {
            _args = [
              "monitor.removed"
              (mkLuaInline ''
                function()
                  hl.exec_cmd(${toLua "${scripts.sync-xwayland-dpi}"})
                  ${optionalString config.services.configured.hyprsunset.enable "hl.exec_cmd(${toLua "${scripts.nightlight} sync"})"}
                end'')
            ];
          }
        ];
        bind =
          [
            (bindd "SUPER + q" "Kill active window" "hl.dsp.window.close()")

            (bindd "SUPER + Tab" "Cycle next window" (exec "${scripts.cycle-windows "next"}"))
            (bindd "SUPER + SHIFT + Tab" "Cycle previous window" (exec "${scripts.cycle-windows "prev"}"))

            (bindd "SUPER + h" "Move focus left" ''hl.dsp.focus({ direction = "l" })'')
            (bindd "SUPER + l" "Move focus right" ''hl.dsp.focus({ direction = "r" })'')
            (bindd "SUPER + k" "Move focus up" ''hl.dsp.focus({ direction = "u" })'')
            (bindd "SUPER + j" "Move focus down" ''hl.dsp.focus({ direction = "d" })'')

            (bindd "SUPER + h" "Bring active to top left" "hl.dsp.window.bring_to_top()")
            (bindd "SUPER + l" "Bring active to top right" "hl.dsp.window.bring_to_top()")
            (bindd "SUPER + k" "Bring active to top up" "hl.dsp.window.bring_to_top()")
            (bindd "SUPER + j" "Bring active to top down" "hl.dsp.window.bring_to_top()")

            (bindd "SUPER + CTRL + t" "Toggle split vertical/horizontal" ''hl.dsp.layout("togglesplit")'')

            (bindd "SUPER + Return" "Open Ghostty Terminal Emulator" (exec (lib.getExe pkgs.ghostty)))
            (bindd "SUPER + F" "Toggle fullscreen" "hl.dsp.window.fullscreen()")
            (bindd "SUPER + g" "Toggle zoomed out mode on this workspace" "function() zoomed_out.toggle() end")
            (bindd "SUPER + d" "Launcher" (menu "search"))
            (bindd "SUPER + s" "Simple Screenshot" (exec "${scripts.screenshot}"))
          ]
          ++ lib.optionals host.isDev [
            (bindd "SUPER + SHIFT + x" "Open Linear ticket from clipboard" (exec "${scripts.open-linear-ticket}"))
          ]
          ++ lib.optionals (host.isDev && config.programs.configured.browser-integration.enable) [
            (bindd "SUPER + n" "Jump to Pinned Tab" (menu "pins"))
          ]
          ++ [
            (bindd "SUPER + E" "Toggle file manager workspace" ''hl.dsp.workspace.toggle_special("yazi")'')
            (bindd "SUPER + E" "Launch file manager if not running" (exec "${scripts.launch-once {
              command = "${lib.getExe pkgs.ghostty} --class=ghostty.yazi_scratchpad -e ${pkgs.yazi}/bin/yazi ~/Downloads/";
              grep = "ghostty.yazi_scratchpad";
            }}"))
            (bindd "SUPER + m" "Emoji Picker" (menu "emoji"))
            (bindd "SUPER + c" (
              if hasHeyComputer
              then "Wolfram|Alpha & ${hcCopy.ai} Calculator"
              else "Query Wolfram|Alpha with ChatGPT fallback"
            ) (menu "calc"))

            (bindd "F8" "Toggle Spotify Workspace" ''hl.dsp.workspace.toggle_special("spotify_player")'')
            (bindd "F8" "Launch Spotify if not running" (exec "${scripts.spotify-player-launch}"))

            (bindd "SUPER + F8" "Like current track on Spotify" (exec "${scripts.spotify-like}"))
            (bindd "SHIFT + F8" "Play a random album of the day" (exec "${scripts.random-album-of-the-day}"))
          ]
          ++ lib.optionals (sideBrowser != null) [
            (bindd "F12" "Toggle ${sideBrowser.title} Workspace" ''hl.dsp.workspace.toggle_special("${sideBrowser.name}")'')
            (bindd "F12" "Launch ${sideBrowser.title} if not running" (exec "${scripts.launch-once {
              inherit (sideBrowser) command;
              grep = sideBrowser.windowClass;
            }}"))
          ]
          ++ [
            (bindd "SUPER + SHIFT + Return" "SSH Session Selection" (menu "ssh"))
          ]
          ++ lib.optionals (systemArgs ? gitlab) [
            (bindd "SUPER + SHIFT + G" "GitLab MR search" (menu "gitlab"))
          ]
          ++ [
            (bindd "SUPER + SHIFT + Space" "Toggle active window floating" ''hl.dsp.window.float({ action = "toggle" })'')
            (bindd "SUPER + ALT + Space" "Toggle workspace floating" toggleWorkspaceFloating)
            (bindd "SUPER + SHIFT + s" "Take Screenshot and then edit it" (exec "${scripts.screenshot} edit"))
            (bindd "SUPER + SHIFT + F" "Toggle fake fullscreen" toggleFakeFullscreen)
            (bindd "SUPER + SHIFT + N" "Move current workspace to next monitor" ''hl.dsp.workspace.move({ monitor = "+1" })'')
            (bindd "SUPER + SHIFT + t" "Translate" (menu "translate"))
            (bindd "SUPER + SHIFT + c" "Toggle Notification Center" (exec "${pkgs.swaynotificationcenter}/bin/swaync-client -t"))
            (bindd "SUPER + SHIFT + d" "Toggle Dark Mode" (exec "${pkgs.darkman}/bin/darkman toggle"))
            (bindd "SUPER + SHIFT + w" "Change Wallpaper" (menu "wallpaper"))
            (bindd "SUPER + SHIFT + z" "Toggle zen mode" (exec "${scripts.toggle-zen}"))
            (bindd "SUPER + SHIFT + P" "Color picker" (exec "${pkgs.hyprpicker}/bin/hyprpicker -a"))
            (bindd "SUPER + SHIFT + q" "Power Menu" (menu "power"))
          ]
          ++ lib.optionals has1Password [
            (bindd "SUPER + SHIFT + i" "1Password quick access" (exec "${pkgs._1password-gui}/bin/1password --quick-access"))
          ]
          ++ [
            (bindd "SUPER + SHIFT + v" "Clipboard History" (menu "clipboard"))
            (bindd "SUPER + SHIFT + o" "Obsidian Search" (menu "obsidian"))

            (bindd "SUPER + CTRL + s" "Copy text from screen using OCR" (exec "${scripts.ocr-screenshot}"))

            # bound to mousewheel left/right
            (bindd "CTRL + SHIFT + Left" "Previous workspace" ''hl.dsp.focus({ workspace = "m-1" })'')
            (bindd "CTRL + SHIFT + Right" "Next workspace" ''hl.dsp.focus({ workspace = "m+1" })'')
          ]
          ++ (
            builtins.concatLists (builtins.genList (
                i: let
                  ws = i + 1;
                in [
                  (bindd "SUPER + ${toString ws}" "Switch to workspace ${toString ws}" ''hl.dsp.focus({ workspace = ${toString ws} })'')
                  (bindd "SUPER + SHIFT + ${toString ws}" "Move to workspace ${toString ws}" ''hl.dsp.window.move({ workspace = ${toString ws} })'')
                  (bindd "SUPER + CTRL + ${toString ws}" "Move to workspace ${toString ws} silently" ''hl.dsp.window.move({ workspace = ${toString ws}, follow = false })'')
                ]
              )
              9)
          )
          ++ lib.optionals host.hasBluetooth [
            (bindd "SUPER + SHIFT + b" "Bluetooth" (menu "bluetooth"))
          ]
          ++ lib.optionals config.programs.configured.npu-dictate.enable [
            (bindd "SUPER + v" "Dictate (hold to talk)" (exec "${npuDictate} start"))
            # On key release (r flag), ignore mods (i) and bubble through (n).
            # Transparent (t): releasing anything else while v is held (Super first,
            # a mouse click) shadows an ordinary release bind, and the stop is never sent.
            (binddrint "v" "Dictate (transcribe)" (exec "${npuDictate} stop"))
          ]
          ++ lib.optionals (config.programs.configured.npu-dictate.enable && hasHeyComputer) [
            # Reuses the `binddrint "v"` release bind above so no second letter spawns `stop` on release;
            # `quiet-speech` stops any ongoing TTS playback immediately on key press.
            (bindd "SUPER + ALT + v" "${hcCopy.ask} (hold to talk)" (exec "${scripts.waybar-hey-computer} quiet-speech; ${npuDictate} start --to assistant"))
          ]
          ++ lib.optionals config.programs.configured.npu-dictate.wake.enable [
            (bindd "SUPER + CTRL + v" "Toggle ${hcCopy.app} wake word" (exec "${toggleWakeword}"))
          ]
          # With npu-dictate the same key also listens, see extraConfig
          ++ lib.optionals (hasHeyComputer && !config.programs.configured.npu-dictate.enable) [
            (bindd "SUPER + a" hcCopy.ask (menu "ask"))
          ]
          ++ lib.optionals hasHeyComputer [
            (bindd "SUPER + SHIFT + a" hcCopy.conversationsTitle (menu "history"))
            (bindd "SUPER + CTRL + a" hcCopy.toggleApp toggleHeyComputerViewer)
            (bindd "SUPER + SHIFT + F8" "${hcCopy.ask} about current Spotify track" (exec "${scripts.spotify-info}"))
          ]
          ++ [
            # Allow on lockscreen (locked) and allow repeat (repeating)
            (binddle "XF86AudioRaiseVolume" "Increase volume" (exec volumeUp))
            (binddle "XF86AudioLowerVolume" "Decrease volume" (exec volumeDown))
            (binddle "XF86AudioMute" "Mute audio" (exec "${pkgs.pamixer}/bin/pamixer -t"))
            (binddle "XF86AudioMicMute" "Mute microphone" (exec "${pkgs.pamixer}/bin/pamixer --default-source -t"))
            (binddle "XF86AudioPlay" "Toggle media playback" (exec "${pkgs.waybar-mpris}/bin/waybar-mpris --send toggle"))
            (binddle "XF86AudioPause" "Toggle media playback" (exec "${pkgs.waybar-mpris}/bin/waybar-mpris --send toggle"))
            (binddle "XF86AudioNext" "Next track" (exec "${pkgs.waybar-mpris}/bin/waybar-mpris --send player-next"))
            (binddle "XF86AudioPrev" "Previous track" (exec "${pkgs.waybar-mpris}/bin/waybar-mpris --send player-prev"))
            (binddle "XF86MonBrightnessUp" "Increase brightness" (exec "${scripts.adjust-brightness} +5"))
            (binddle "XF86MonBrightnessDown" "Decrease brightness" (exec "${scripts.adjust-brightness} -5"))
            (binddle "XF86KbdBrightnessUp" "Increase keyboard brightness" (exec "${scripts.adjust-kbd-brightness} up"))
            (binddle "XF86KbdBrightnessDown" "Decrease keyboard brightness" (exec "${scripts.adjust-kbd-brightness} down"))
            (binddle "SHIFT + F1" "Decrease keyboard brightness" (exec "${scripts.adjust-kbd-brightness} down"))
            (binddle "SHIFT + F2" "Increase keyboard brightness" (exec "${scripts.adjust-kbd-brightness} up"))
            (binddle "SUPER + bracketright" "Increase volume" (exec volumeUp))
            (binddle "SUPER + slash" "Decrease volume" (exec volumeDown))
            (binddle "SUPER + p" "Toggle media playback (play/pause)" (exec "${pkgs.waybar-mpris}/bin/waybar-mpris --send toggle"))
            (binddle "SUPER + backslash" "Mute audio" (exec "${pkgs.pamixer}/bin/pamixer -t"))
            (binddle "SUPER + SHIFT + bracketright" "Increase brightness" (exec "${scripts.adjust-brightness} +5"))
            (binddle "SUPER + SHIFT + slash" "Decrease brightness" (exec "${scripts.adjust-brightness} -5"))

            # A drag/resize ends at the next key or mouse-button event: in practice releasing
            # the button, X/Y/Z or SUPER
            (bindd "SUPER + mouse:272" "Move window" "hl.dsp.window.drag()")
            (bindd "SUPER + mouse:273" "Resize window" "hl.dsp.window.resize()")
            (bindd "SUPER + X" "Resize window" "hl.dsp.window.resize()")
            (bindd "SUPER + Y" "Move window" "hl.dsp.window.drag()")
            (bindd "SUPER + Z" "Move window" "hl.dsp.window.drag()")

            # Allow repeat (repeating = true)
            (bindde "SUPER + SHIFT + h" "Move window left" (moveOrTile "l" (-30) 0))
            (bindde "SUPER + SHIFT + l" "Move window right" (moveOrTile "r" 30 0))
            (bindde "SUPER + SHIFT + k" "Move window up" (moveOrTile "u" 0 (-30)))
            (bindde "SUPER + SHIFT + j" "Move window down" (moveOrTile "d" 0 30))

            (bindde "SUPER + ALT + l" "Resize window right" ''hl.dsp.window.resize({ x = 30, y = 0, relative = true })'')
            (bindde "SUPER + ALT + h" "Resize window left" ''hl.dsp.window.resize({ x = -30, y = 0, relative = true })'')
            (bindde "SUPER + ALT + k" "Resize window up" ''hl.dsp.window.resize({ x = 0, y = -30, relative = true })'')
            (bindde "SUPER + ALT + j" "Resize window down" ''hl.dsp.window.resize({ x = 0, y = 30, relative = true })'')
          ];
      };
      extraConfig =
        # lua
        ''
          -- Loaded by the config rather than home-manager's `plugins` (a one-off `hyprctl plugin load`
          -- on hyprland.start), so a rebuild that changes the store path swaps the loaded plugin. After a
          -- Hyprland bump the new build refuses the still-running compositor until Hyprland restarts
          hl.plugin.load("${pkgs.hyprlandPlugins.hypr-dynamic-cursors}/lib/libhypr-dynamic-cursors.so")

          -- The plugin is loaded after this file has run and then reloads the config. Its options exist
          -- only while it is loaded; setting them otherwise is an unknown-key error
          if hl.get_config("plugin.dynamic_cursors.enabled") ~= nil then
            hl.config({
              plugin = {
                dynamic_cursors = {
                  enabled = true,
                  threshold = 1,
                  mode = "tilt",
                  shake = {
                    enabled = false,
                  },
                },
              },
            })
          end
        ''
        # macOS Tahoe / Mission Control-style workspace overview (3-finger swipe up/down)
        + lib.optionalString cfg.hyprtasking.enable
        # lua
        ''

          hl.plugin.load("${pkgs.hyprlandPlugins.hyprtasking}/lib/libhyprtasking.so")

          if hl.get_config("plugin.hyprtasking.layout") ~= nil then
            local theme_mode = "dark"
            local mode_file = io.open((os.getenv("HOME") or "") .. "/.theme/mode", "r")
            if mode_file ~= nil then
              local raw = mode_file:read("*l")
              mode_file:close()
              if raw == "light" then
                theme_mode = "light"
              end
            end

            local is_light = theme_mode == "light"
            local ht_gestures = {
              enabled = false,
              open_distance = 180,
            }
            if hl.get_config("plugin.hyprtasking.gestures.workspace_swipe_forever") ~= nil then
              ht_gestures.workspace_swipe_forever = true
            end
            hl.config({
              general = {
                col = {
                  active_border = is_light and "rgba(${darkBgHex}99)" or "rgba(ffffffcc)",
                  inactive_border = is_light and "rgba(${darkBgHex}22)" or "rgba(ffffff24)",
                },
              },
              plugin = {
                hyprtasking = {
                  layout = "linear",
                  bg_color = is_light and 0xa8${lightBgHex} or 0x94${darkBgHex},
                  gap_size = 12,
                  border_size = 2,
                  exit_on_hovered = true,
                  warp_on_move_window = 1,
                  close_overview_on_reload = true,
                  gestures = ht_gestures,
                  linear = {
                    top = true,
                    height = 170,
                    scroll_speed = 1.0,
                    blur = true,
                    workspace_margin = 24,
                    workspace_scale = 0.0,
                    workspace_dim = 0.0,
                    workspace_blur = false,
                  },
                },
              },
            })
          end
        ''
        # Hold SUPER + a and speak to Computer, or tap it and type. Escape while the
        # key is down throws the words away.
        + lib.optionalString (hasHeyComputer && config.programs.configured.npu-dictate.enable)
        # lua
        ''

          local ask = { down = false }

          local function ask_over(request)
            if not ask.down then return end
            ask.down = false
            hl.dispatch(hl.dsp.submap("reset"))
            hl.dispatch(hl.dsp.exec_cmd("${config.programs.npu-dictate.package}/bin/npu-dictate-send " .. request))
          end

          hl.bind("SUPER + a", function()
            ask.down = true
            hl.dispatch(hl.dsp.submap("ask_hold"))
            hl.dispatch(hl.dsp.exec_cmd(${toLua "${config.programs.npu-dictate.package}/bin/npu-dictate-send hold || ${scripts.menu} ask"}))
          end, { description = ${toLua "${hcCopy.ask} (hold to talk, tap to type)"} })

          hl.bind("a", function() ask_over("stop") end, {
            description = ${toLua "${hcCopy.ask} (key up)"},
            release = true, ignore_mods = true, transparent = true, non_consuming = true,
            locked = true,
          })

          hl.define_submap("ask_hold", function()
            hl.bind("Escape", function() ask_over("cancel") end,
              { description = ${toLua "${hcCopy.ask} (throw the words away)"}, ignore_mods = true })
          end)
        ''
        # Continuous macOS-like screen zoom on CTRL + scroll. Takes CTRL + scroll away from
        # applications (e.g. page zoom in browsers), hence only on dev hosts
        + lib.optionalString host.isDev
        # lua
        ''

          hl.plugin.load("${pkgs.hyprlandPlugins.macos-zoom}/lib/macos-zoom.so")

          if hl.get_config("plugin.macos_zoom.raw_scroll") ~= nil then
            hl.config({
              plugin = {
                macos_zoom = {
                  raw_scroll = true,
                  modifier = "CTRL",
                  consume_scroll = true,
                  sensitivity = 0.01,
                  max_factor = 40.0,
                  independent_displays = true,
                  -- the touchpad scrolls naturally; zoom in when the fingers move up, as on macOS
                  invert_touchpad = true,
                  -- keep zooming and slow down after the fingers lift
                  momentum = true,
                  momentum_decay = 300.0,
                },
              },
            })
          end
        ''
        # Side buttons as wheel modifiers (mirrors LinearMouse on macOS): hold back
        # (mouse:275) and scroll to send Alt+h / Alt+l, hold forward (mouse:276) and
        # scroll to switch workspaces. A press enters a submap where the wheel is bound;
        # a press without any scroll is re-sent as a plain click on release, so back and
        # forward keep working (but reach apps only on release, never held down).
        + lib.optionalString host.isDev
        # lua
        ''

          -- onAxisEvent passes every wheel event within the delay to the app before
          -- matching binds, which would leak scrolling into the page while a side
          -- button is held. The side submaps are the only wheel binds; they throttle
          -- themselves below and consume the events in between.
          hl.config({ binds = { scroll_event_delay = 0 } })

          local side = { armed = nil, scrolled = false, cooling = false, gen = 0 }

          -- Explicit down + up: wheel binds count as pressed and never release, so
          -- send_shortcut would leave the key held
          local function side_tap(mods, key)
            hl.dispatch(hl.dsp.send_key_state({ mods = mods, key = key, state = "down" }))
            hl.dispatch(hl.dsp.send_key_state({ mods = mods, key = key, state = "up" }))
          end

          -- One action per notch burst of a high-resolution wheel
          local function side_wheel(fn)
            return function()
              side.scrolled = true
              if side.cooling then
                return
              end
              side.cooling = true
              side.gen = side.gen + 1
              local gen = side.gen
              hl.timer(function()
                if gen == side.gen then
                  side.cooling = false
                end
              end, { timeout = 120, type = "oneshot" })
              fn()
            end
          end

          local function side_chord(button, submap, what, up, down)
            hl.bind(button, function()
              side.armed = button
              side.scrolled = false
              hl.dispatch(hl.dsp.submap(submap))
            end, { description = what .. " (hold and scroll)" })
            -- A release is matched against the submap at press time, and a consumed
            -- wheel bind shadows non-transparent binds of held buttons: so this bind
            -- lives outside the submap and is transparent. send_key_state hands the
            -- click straight to the surface under the cursor, bypassing binds.
            -- With a modifier held the press bind does not match and the app got the
            -- real press, so only a press taken here (armed) is re-sent.
            hl.bind(button, function()
              if side.armed ~= button then
                return
              end
              side.armed = nil
              hl.dispatch(hl.dsp.submap("reset"))
              if not side.scrolled then
                side_tap("", button)
              end
            end, {
              release = true,
              transparent = true,
              ignore_mods = true,
              description = what .. " (leave, or click when not scrolled)",
            })
            hl.define_submap(submap, function()
              hl.bind("mouse_up", side_wheel(up[1]), { description = up[2] })
              hl.bind("mouse_down", side_wheel(down[1]), { description = down[2] })
            end)
          end

          side_chord("mouse:275", "side_back", "Back button: Alt+h / Alt+l",
            { function() side_tap("ALT", "h") end, "Send Alt+h" },
            { function() side_tap("ALT", "l") end, "Send Alt+l" })
          side_chord("mouse:276", "side_forward", "Forward button: switch workspace",
            { function() hl.dispatch(hl.dsp.focus({ workspace = "m-1" })) end, "Previous workspace" },
            { function() hl.dispatch(hl.dsp.focus({ workspace = "m+1" })) end, "Next workspace" })
        ''
        # Pin the secondary browser profile to its own workspace. Chromium shares
        # one window class and one process across all profiles in a user data
        # dir, so a static window rule cannot tell Default and Secondary apart.
        + lib.optionalString pinSecondaryBrowser
        # lua
        ''

          local secondary_browser_ws = ${toString secondaryWorkspace}
          local secondary_browser_rule = hl.window_rule({
            name = "secondary-browser",
            match = {
              initial_class = "^(${browser.windowClass})$",
            },
            workspace = secondary_browser_ws,
            enabled = false,
          })
          local browser_ws_marker = (os.getenv("XDG_RUNTIME_DIR") or "/tmp") .. "/hypr-browser-workspace"
          local browser_open_early = {}

          local function consume_browser_workspace()
            local f = io.open(browser_ws_marker, "r")
            if f == nil then
              return nil
            end
            local line = f:read("*l")
            f:close()
            os.remove(browser_ws_marker)
            if line == nil then
              return nil
            end
            local ws, exp = line:match("^(%d+)%s+(%d+)$")
            if ws ~= nil and exp ~= nil and os.time() <= tonumber(exp) then
              return tonumber(ws)
            end
            return nil
          end

          local function is_default_browser(w)
            if w == nil then
              return false
            end
            local cls = (w.initial_class ~= nil and w.initial_class ~= "" and w.initial_class) or w.class
            return cls == ${toLua browser.windowClass}
          end

          hl.on("window.open_early", function(w)
            if not is_default_browser(w) then
              return
            end
            local target_ws = consume_browser_workspace()
            if target_ws == nil then
              local active = hl.get_active_window()
              if
                is_default_browser(active)
                and active.workspace ~= nil
                and active.workspace.id == secondary_browser_ws
              then
                target_ws = secondary_browser_ws
              end
            end
            local is_secondary = target_ws == secondary_browser_ws
            secondary_browser_rule:set_enabled(is_secondary)
            if w.address ~= nil then
              browser_open_early[w.address] = is_secondary
            end
          end)

          hl.on("window.open", function(w)
            if not is_default_browser(w) then
              return
            end
            secondary_browser_rule:set_enabled(false)
            local is_secondary = nil
            if w.address ~= nil then
              is_secondary = browser_open_early[w.address]
              browser_open_early[w.address] = nil
            end
            if is_secondary == nil then
              is_secondary = consume_browser_workspace() == secondary_browser_ws
            end
            if is_secondary and (w.workspace == nil or w.workspace.id ~= secondary_browser_ws) then
              hl.dispatch(hl.dsp.window.move({ window = w, workspace = secondary_browser_ws }))
            end
          end)

          hl.on("window.destroy", function(w)
            if w ~= nil and w.address ~= nil then
              browser_open_early[w.address] = nil
            end
          end)
        ''
        # Shared by the scratchpads and zoomed-out mode below: rectangles keyed by a
        # display's logical size (home-manager/scratchpads.nix, zoomedOut.nix),
        # measured from its top-left corner, turned into gaps_out
        # lua
        + ''

          display_fit = { min_gap = 8 }

          function display_fit.logical_size(m)
            local w, h = m.width / m.scale, m.height / m.scale
            if (m.transform or 0) % 2 == 1 then
              w, h = h, w
            end
            return math.floor(w + 0.5), math.floor(h + 0.5)
          end

          -- The entry (a rectangle or a list of them) for a display: its own, or the
          -- closest one scaled to it; fields other than x, y, w and h are kept
          function display_fit.pick(sizes, w, h)
            local exact = sizes[w .. "x" .. h]
            if exact ~= nil then
              return exact
            end
            local best, best_w, best_h, best_d
            for key, entry in pairs(sizes) do
              local kw, kh = key:match("^(%d+)x(%d+)$")
              kw, kh = tonumber(kw), tonumber(kh)
              local d = math.abs(kw - w) + math.abs(kh - h)
              if best_d == nil or d < best_d or (d == best_d and key < best_w .. "x" .. best_h) then
                best, best_w, best_h, best_d = entry, kw, kh, d
              end
            end
            local function scale(r)
              local out = {}
              for k, v in pairs(r) do
                out[k] = v
              end
              out.x = math.floor(r.x * w / best_w + 0.5)
              out.y = math.floor(r.y * h / best_h + 0.5)
              out.w = math.floor(r.w * w / best_w + 0.5)
              out.h = math.floor(r.h * h / best_h + 0.5)
              return out
            end
            if best.x ~= nil then
              return scale(best)
            end
            local scaled = {}
            for i, r in ipairs(best) do
              scaled[i] = scale(r)
            end
            return scaled
          end

          -- gaps_out counts from the edge of what bars reserve, the rectangle from the display's
          function display_fit.gaps(r, w, h, reserved)
            reserved = type(reserved) == "table" and reserved or {}
            local function gap(v, res)
              return math.max(display_fit.min_gap, math.floor(v - (res or 0) + 0.5))
            end
            return {
              top = gap(r.y, reserved.top),
              right = gap(w - r.x - r.w, reserved.right),
              bottom = gap(h - r.y - r.h, reserved.bottom),
              left = gap(r.x, reserved.left),
            }
          end
        ''
        # Newly opened hey-computer viewers always surface on special:hey_computer
        # on the active monitor (even if another special workspace was visible);
        # its scrolling layout and size come from the scratchpads below.
        + lib.optionalString config.programs.configured.hey-computer.enable
        # lua
        ''

          local hc_special = "special:hey_computer"
          local function is_hc_viewer(w)
            return w ~= nil and (w.initial_class == "hey_computer.answer" or w.class == "hey_computer.answer")
          end

          hl.on("window.open", function(w)
            if not is_hc_viewer(w) then
              return
            end
            if w.workspace == nil or w.workspace.name ~= hc_special then
              hl.dispatch(hl.dsp.window.move({ window = w, workspace = hc_special, follow = false }))
            end
            local active_special = hl.get_active_special_workspace()
            if active_special == nil or active_special.name ~= hc_special then
              hl.dispatch(hl.dsp.workspace.toggle_special("hey_computer"))
            end
            hl.dispatch(hl.dsp.focus({ window = w }))
          end)
        ''
        # Scratchpads and popups (home-manager/scratchpads.nix): each special
        # workspace gets gaps_out for the display it shows on, so its windows tile
        # into that rectangle. A hidden one is prepared for the focused monitor,
        # where it will open. Column widths (scrolling) are reset only when they
        # change, so columns resized by hand stay.
        # lua
        + ''

          scratchpads = {
            specs = ${toLua scratchpads},
            rules = {},
            columns = {},
          }
          for name, spec in pairs(scratchpads.specs) do
            hl.workspace_rule({ workspace = "special:" .. name, layout = spec.layout or "dwindle" })
          end

          local function sp_apply(name, m, visible)
            local spec = scratchpads.specs[name]
            if spec == nil or m == nil then
              return
            end
            local w, h = display_fit.logical_size(m)
            local r = display_fit.pick(spec.sizes, w, h)
            local gaps = display_fit.gaps(r, w, h, m.reserved)
            local key = string.format("%d:%d:%d:%d", gaps.top, gaps.right, gaps.bottom, gaps.left)
            local rules = scratchpads.rules[name] or {}
            scratchpads.rules[name] = rules
            for k, rule in pairs(rules) do
              if k ~= key and rule:is_enabled() then
                rule:set_enabled(false)
              end
            end
            if rules[key] == nil then
              rules[key] = hl.workspace_rule({ workspace = "special:" .. name, layout = spec.layout or "dwindle", gaps_out = gaps })
            elseif not rules[key]:is_enabled() then
              rules[key]:set_enabled(true)
            end
            if visible and r.columnWidth ~= nil and scratchpads.columns[name] ~= r.columnWidth then
              scratchpads.columns[name] = r.columnWidth
              hl.config({ scrolling = { column_width = r.columnWidth } })
              -- colresize acts on the focused workspace
              local active = hl.get_active_special_workspace()
              if active ~= nil and active.name == "special:" .. name then
                hl.dispatch(hl.dsp.layout(string.format("colresize all %.2f", r.columnWidth)))
              end
            end
          end

          function scratchpads.fit_all()
            local shown = {}
            for _, m in ipairs(hl.get_monitors()) do
              local ws = m.active_special_workspace
              local name = ws ~= nil and ws.name:match("^special:(.+)$") or nil
              if name ~= nil and scratchpads.specs[name] ~= nil then
                shown[name] = true
                sp_apply(name, m, true)
              end
            end
            local focused = hl.get_active_monitor()
            for name in pairs(scratchpads.specs) do
              if not shown[name] then
                sp_apply(name, focused, false)
              end
            end
          end

          for _, event in ipairs({
            "hyprland.start",
            "config.reloaded",
            "workspace.special_active",
            "workspace.move_to_monitor",
            "monitor.added",
            "monitor.removed",
            "monitor.focused",
            "monitor.layout_changed",
            "layer.opened",
            "layer.closed",
          }) do
            hl.on(event, function()
              pcall(scratchpads.fit_all)
            end)
          end
          pcall(scratchpads.fit_all)
        ''
        # Zoomed-out mode (SUPER+G, sizes and defaults in home-manager/zoomedOut.nix):
        # per workspace, gaps_out shrinks its tiled area to the rectangle for its
        # display and tiled-window count. One workspace rule per workspace and
        # count tier (r[id-id]w[tvN]) so Hyprland follows the window count itself.
        # When a zoomed-out workspace reaches 2 or 3 tiled windows (or moves to
        # another display), sync() also sets the tier's dwindle splits once, so
        # splits dragged by hand stay until the count changes again.
        # A toggle is kept (also across `hyprctl reload`) until the workspace
        # moves to another monitor. Game mode calls zoomed_out.suspend(true).
        # lua
        + ''

          zoomed_out = {
            sizes = ${toLua zoomedOut.hyprland},
            high_res_min_width = ${toString zoomedOut.highResMinWidth},
            auto = ${boolToString cfg.zoomedOut.auto},
            default_on = {},
            tiers = { "w[tv1]", "w[tv2]", "w[tv3-999]" },
            state_file = (os.getenv("XDG_RUNTIME_DIR") or "/tmp") .. "/hypr-zoomed-out",
            overrides = {},
            rules = {},
            -- per workspace id: the tier and display its layout was last set for
            layouts = {},
            suspended = false,
            seeding = false,
            pending = 0,
          }
          for _, id in ipairs(${toLua zoomedOut.defaultOnWorkspaces}) do
            zoomed_out.default_on[id] = true
          end

          do
            local f = io.open(zoomed_out.state_file, "r")
            if f ~= nil then
              for line in f:lines() do
                local id, monitor, state = line:match("^(%-?%d+) (%S+) (%a+)$")
                if id ~= nil then
                  zoomed_out.overrides[tonumber(id)] = { on = state == "on", monitor = monitor }
                end
              end
              f:close()
            end
          end

          local function zo_save()
            local f = io.open(zoomed_out.state_file, "w")
            if f == nil then
              return
            end
            for id, o in pairs(zoomed_out.overrides) do
              f:write(string.format("%d %s %s\n", id, o.monitor, o.on and "on" or "off"))
            end
            f:close()
          end

          local zo_logical_size = display_fit.logical_size
          local zo_gaps = display_fit.gaps
          local function zo_rects(w, h)
            return display_fit.pick(zoomed_out.sizes, w, h)
          end

          local function zo_is_on(ws, monitor, width)
            local o = zoomed_out.overrides[ws.id]
            if o ~= nil then
              if o.monitor == monitor.name then
                return o.on
              end
              zoomed_out.overrides[ws.id] = nil
              zoomed_out.dirty = true
            end
            return zoomed_out.auto and (width >= zoomed_out.high_res_min_width or zoomed_out.default_on[ws.id] == true)
          end

          local function zo_regular(ws)
            return ws ~= nil and not ws.special and ws.id ~= nil and ws.id > 0 and ws.monitor ~= nil
          end

          local function zo_tiled(ws)
            local out = {}
            for _, w in ipairs(hl.get_windows({ workspace = ws, floating = false })) do
              if w.mapped and not w.hidden then
                table.insert(out, w)
              end
            end
            return out
          end

          local function zo_near(a, b)
            return math.abs(a - b) <= 1
          end

          -- The share of `first` in the dwindle node it splits with `second` along axis "x" or "y"
          local function zo_share(first, second, axis)
            local gap = second.at[axis] - (first.at[axis] + first.size[axis])
            return (first.size[axis] + gap / 2) / (second.at[axis] + second.size[axis] - first.at[axis])
          end

          -- splitratio only changes the focused window's node, by a delta (1.0 = even)
          local function zo_set_split(w, current, target)
            hl.dispatch(hl.dsp.focus({ window = w }))
            hl.dispatch(hl.dsp.layout(string.format("splitratio %.4f", 2 * (target - current))))
          end

          local function zo_layout_steps(ws, spec)
            local wins = zo_tiled(ws)
            if spec.split == nil or #wins < 2 or #wins > 3 or (#wins == 3 and spec.stackSplit == nil) then
              return
            end
            if #wins == 2 then
              local a, b = wins[1], wins[2]
              if b.at.x < a.at.x then
                a, b = b, a
              end
              if zo_near(a.at.y, b.at.y) then
                zo_set_split(a, zo_share(a, b, "x"), spec.split)
              end
              return
            end
            -- 3 windows: one over the full height on the left, two stacked on the right
            local x0, y0, x1, y1
            local function refresh()
              wins = zo_tiled(ws)
              x0, y0, x1, y1 = math.huge, math.huge, -math.huge, -math.huge
              for _, w in ipairs(wins) do
                x0, y0 = math.min(x0, w.at.x), math.min(y0, w.at.y)
                x1, y1 = math.max(x1, w.at.x + w.size.x), math.max(y1, w.at.y + w.size.y)
              end
            end
            local function find(pred)
              for _, w in ipairs(wins) do
                if pred(w) then
                  return w
                end
              end
            end
            local function full_height(w)
              return zo_near(w.at.y, y0) and zo_near(w.at.y + w.size.y, y1)
            end
            refresh()
            local tall = find(full_height)
            if tall == nil then
              local wide = find(function(w)
                return zo_near(w.at.x, x0) and zo_near(w.at.x + w.size.x, x1)
              end)
              if wide == nil then
                return
              end
              hl.dispatch(hl.dsp.focus({ window = wide }))
              hl.dispatch(hl.dsp.layout("togglesplit"))
              refresh()
              tall = find(full_height)
              if tall == nil then
                return
              end
            end
            local tall_address = tall.address
            local function others()
              local list = {}
              for _, w in ipairs(wins) do
                if w.address == tall_address then
                  tall = w
                else
                  table.insert(list, w)
                end
              end
              table.sort(list, function(a, b)
                return a.at.y < b.at.y or (a.at.y == b.at.y and a.at.x < b.at.x)
              end)
              return list
            end
            if not zo_near(tall.at.x, x0) then
              hl.dispatch(hl.dsp.focus({ window = tall }))
              hl.dispatch(hl.dsp.layout("swapsplit"))
              refresh()
            end
            local stack = others()
            if #stack ~= 2 then
              return
            end
            if zo_near(stack[1].at.y, stack[2].at.y) then
              hl.dispatch(hl.dsp.focus({ window = stack[1] }))
              hl.dispatch(hl.dsp.layout("togglesplit"))
              refresh()
              stack = others()
            end
            zo_set_split(tall, zo_share(tall, stack[1], "x"), spec.split)
            refresh()
            stack = others()
            zo_set_split(stack[1], zo_share(stack[1], stack[2], "y"), spec.stackSplit)
          end

          local function zo_apply_layout(ws, spec)
            local no_warps = hl.get_config("cursor.no_warps")
            local active = hl.get_active_window()
            hl.config({ cursor = { no_warps = true } })
            pcall(zo_layout_steps, ws, spec)
            if active ~= nil then
              hl.dispatch(hl.dsp.focus({ window = active }))
            end
            hl.config({ cursor = { no_warps = no_warps == true } })
          end

          function zoomed_out.sync()
            local wanted = {}
            local layouts = {}
            local to_layout = {}
            if not zoomed_out.suspended then
              for _, ws in ipairs(hl.get_workspaces()) do
                if zo_regular(ws) then
                  local m = ws.monitor
                  local w, h = zo_logical_size(m)
                  if zo_is_on(ws, m, w) then
                    local rects = zo_rects(w, h)
                    local count = #zo_tiled(ws)
                    local layout = string.format("%d@%dx%d", math.min(count, #rects), w, h)
                    layouts[ws.id] = layout
                    if zoomed_out.layouts[ws.id] ~= layout and not zoomed_out.seeding and (count == 2 or count == 3) then
                      table.insert(to_layout, { ws = ws, spec = rects[count] or rects[#rects] })
                    end
                    for tier, selector in ipairs(zoomed_out.tiers) do
                      local gaps = zo_gaps(rects[math.min(tier, #rects)], w, h, m.reserved)
                      local key = string.format("%d:%d:%d:%d:%d:%d", ws.id, tier, gaps.top, gaps.right, gaps.bottom, gaps.left)
                      wanted[key] = true
                      if zoomed_out.rules[key] == nil then
                        zoomed_out.rules[key] = hl.workspace_rule({
                          workspace = string.format("r[%d-%d]%s", ws.id, ws.id, selector),
                          gaps_out = gaps,
                          animation = "slidefade 15%",
                          enabled = false,
                        })
                      end
                    end
                  end
                end
              end
            end
            -- disable before enabling, so a workspace never has two rules for one tier
            for key, rule in pairs(zoomed_out.rules) do
              if not wanted[key] and rule:is_enabled() then
                rule:set_enabled(false)
              end
            end
            for key in pairs(wanted) do
              if not zoomed_out.rules[key]:is_enabled() then
                zoomed_out.rules[key]:set_enabled(true)
              end
            end
            zoomed_out.layouts = layouts
            for _, item in ipairs(to_layout) do
              zo_apply_layout(item.ws, item.spec)
            end
            if zoomed_out.dirty then
              zoomed_out.dirty = false
              zo_save()
            end
          end

          -- Window events come in bursts and before the new layout settles
          function zoomed_out.schedule()
            zoomed_out.pending = zoomed_out.pending + 1
            local pending = zoomed_out.pending
            zoomed_out.timer = hl.timer(function()
              if pending == zoomed_out.pending then
                zoomed_out.sync()
              end
            end, { timeout = 60, type = "oneshot" })
          end

          -- Records the current tiers without setting layouts, so a reload keeps hand-made splits
          local function zo_seed()
            zoomed_out.seeding = true
            pcall(zoomed_out.sync)
            zoomed_out.seeding = false
          end

          function zoomed_out.toggle()
            local ws = hl.get_active_workspace()
            if not zo_regular(ws) then
              return
            end
            local w = zo_logical_size(ws.monitor)
            zoomed_out.overrides[ws.id] = { on = not zo_is_on(ws, ws.monitor, w), monitor = ws.monitor.name }
            zoomed_out.dirty = true
            zoomed_out.sync()
          end

          function zoomed_out.suspend(suspended)
            zoomed_out.suspended = suspended
            zoomed_out.sync()
          end

          hl.on("hyprland.start", zo_seed)
          hl.on("config.reloaded", zo_seed)
          for _, event in ipairs({ "window.open", "window.close", "window.move_to_workspace", "window.update_state" }) do
            hl.on(event, function()
              zoomed_out.schedule()
            end)
          end
          for _, event in ipairs({
            "workspace.created",
            "workspace.removed",
            "workspace.move_to_monitor",
            "monitor.added",
            "monitor.removed",
            "monitor.layout_changed",
            "layer.opened",
            "layer.closed",
          }) do
            hl.on(event, function()
              zoomed_out.sync()
            end)
          end
          -- A reload runs this file again in a fresh state, after the workspaces exist
          zo_seed()
        '';
    };
  };
}
