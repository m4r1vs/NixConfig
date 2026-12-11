{
  host,
  lib,
  config,
  osConfig,
  inputs,
  scripts,
  pkgs,
  systemArgs,
  ...
}:
with lib; let
  cfg = config.programs.configured.npu-dictate;
  inherit (host) isDarwin;
  inherit (systemArgs) theme;
  ageSecrets = osConfig.age.secrets or {};
  hasWakeModelSecrets = (ageSecrets ? npu-dictate-hey-computer) || (ageSecrets ? npu-dictate-hey-puter);
  publishWakewordSecretsBin = pkgs.writeShellScriptBin "publish-wakeword-secrets" ''
    exec ${scripts.publish-wakeword-secrets} "$@"
  '';
  toLua = generators.toLua {};
  exec = cmd: "hl.dsp.exec_cmd(${toLua cmd})";

  /*
  What `voice-command browser|whatsapp|obsidian` focuses or starts: the same
  window match, workspace and command the Hyprland module pins the app with
  (programs.configured.hyprland.startupApps). An app a host does not pin gets
  no voice command.
  */
  browser = config.programs.configured.browser.resolved.default;
  browserCommand = concatStringsSep " " ([browser.exe] ++ optional browser.supportsProfiles "--profile-directory=Default" ++ browser.args);
  startupApp = title: isIt: let
    app = findFirst (app: app.match != null && isInt app.workspace && isIt app.match) null config.programs.configured.hyprland.startupApps;
  in
    mapNullable (app: {
      inherit title;
      inherit (app) workspace match;
      launch = mapNullable exec app.command;
    })
    app;
  apps = filterAttrs (_: app: app != null) {
    # Workspace 1 is the default browser's (see browser.nix), started as the
    # login session starts it and as links open it
    browser = {
      inherit (browser) title;
      workspace = 1;
      match =
        {
          class = "^(${browser.windowClass})$";
        }
        // optionalAttrs (browser.name == "zen") {
          initial_title = "^(Zen Browser)";
        };
      launch = exec browserCommand;
    };
    whatsapp = startupApp "WhatsApp" (match: hasPrefix "^(WhatsApp" (match.initial_title or ""));
    obsidian = startupApp "Obsidian" (match: (match.initial_class or "") == "^(md.obsidian.Obsidian)$");
    slack = startupApp "Slack" (match: (match.initial_class or "") == "^(slack)$");
    signal = startupApp "Signal" (match: (match.initial_class or "") == "^(signal)$");
    spotify = startupApp "Spotify" (match: (match.initial_class or "") == "^(spotify)$");
  };
  voiceCommand = scripts.voice-command {
    inherit apps;
    openUrl = exec "${browserCommand} @URL@";
    inherit (config.programs.configured.waybar) weatherLocation;
  };
  run = args: [voiceCommand] ++ args;
in {
  /*
  The upstream flake only builds for x86_64-linux and aarch64-linux, so on
  darwin the imported module's `package` default would point at a missing
  output. Keep it off the darwin hosts entirely.
  */
  imports = optionals (!isDarwin) [
    inputs.npu-dictate.homeManagerModules.default
  ];

  options.programs.configured.npu-dictate = {
    enable = mkEnableOption "Push-to-talk dictation: hold a key and speak; the words appear as you say them and whisper-large-v3-turbo on the NPU replaces them with its transcript";
    voiceCommands.enable = mkOption {
      type = types.bool;
      default = host.isDev;
      description = ''
        Voice commands: a dictation that is only "Browser", "Workspace 3",
        "Wetter" or "open github.com" (see the rules below) runs that instead
        of being typed. There is no way to type such a dictation literally.
      '';
    };
    wake = {
      enable = mkOption {
        type = types.bool;
        default = cfg.enable && !isDarwin && host.isDev && config.programs.configured.hey-computer.enable;
        description = "Enable always-on wakeword detection with PipeWire WebRTC echo cancellation and natural follow-up conversation.";
      };
      micNode = mkOption {
        type = types.nullOr types.str;
        default = null;
        description = "PipeWire capture target.object pinned to the primary microphone for WebRTC echo cancellation.";
      };
      aecSinkNode = mkOption {
        type = types.nullOr types.str;
        default = null;
        description = "Optional PipeWire sink target.object for WebRTC AEC reference monitoring (defaults to @DEFAULT_SINK@).";
      };
    };
    voiceCommand = mkOption {
      type = types.raw;
      readOnly = true;
      internal = true;
      default = {
        script = voiceCommand;
        inherit apps;
      };
      description = "Instantiated voice-command script and resolved app map, shared with hey-computer.";
    };
  };

  config = mkIf cfg.enable (optionalAttrs (!isDarwin) {
    /*
    The daemon owns the microphone and the socket; the window manager binds
    `npu-dictate start` to key press and `npu-dictate stop` to key release
    (see hyprland.nix). The backend it posts to is configured.npu.server on the
    NixOS side.
    */
    home.packages = optional cfg.wake.enable publishWakewordSecretsBin;

    xdg.desktopEntries.wakeword-finetune-fp = mkIf cfg.wake.enable {
      name = "Finetune Wakeword Model after false-positive";
      genericName = "npu-dictate";
      comment = "Add the latest false-positive wakeword clip as a hard negative, retrain, and commit to NixConfig";
      icon = "audio-input-microphone";
      exec = "${scripts.wakeword-finetune-fp}";
      type = "Application";
      categories = ["Audio" "Utility" "Settings"];
    };

    programs.npu-dictate = {
      enable = true;
      /*
      Words show up in the focused field while the key is held, underlined,
      and the NPU transcript replaces them: a short dictation in one piece at
      release, a long one phrase by phrase at pauses. The streaming model
      (Nemotron 3.5, German and English) is a 475 MB fetch and keeps about
      1.5 GB of memory for as long as the daemon runs. The daemon registers as
      the seat's input method for this, so it cannot run next to fcitx5 or
      ibus; where an app offers no text field the text is typed at release as
      before.
      */
      live.enable = true;
      wake = mkIf cfg.wake.enable {
        enable = true;
        device = "hey_computer_aec.source";
        fallbackDevice =
          if cfg.wake.micNode != null
          then cfg.wake.micNode
          else "";
        enabledHeads = ["hey_computer" "hey_puter"];
        headThreshold =
          if hasWakeModelSecrets
          then 0.78
          else 0.72;
        speakerThreshold = 0.55;
        fallbackVoiceprintPath =
          if ageSecrets ? npu-dictate-voiceprint
          then ageSecrets.npu-dictate-voiceprint.path
          else null;
        overlay = true;
        overlayDarkBg = theme.backgroundColor;
        overlayLightBg = theme.backgroundColorLight;
        overlayFontPath = "${pkgs.reforma-fonts}/share/fonts/opentype/Reforma 1969/Reforma1969-Gris.otf";
        followUpSecs = 5.0;
      };
      settings = {
        wake.heads = mkIf cfg.wake.enable (
          optionalAttrs (ageSecrets ? npu-dictate-hey-computer) {
            hey_computer.model = ageSecrets.npu-dictate-hey-computer.path;
          }
          // optionalAttrs (ageSecrets ? npu-dictate-hey-puter) {
            hey_puter.model = ageSecrets.npu-dictate-hey-puter.path;
          }
        );
        server = {
          # Named in the notification when the backend is down
          unit =
            if host.sttServerUnit != null
            then host.sttServerUnit
            else "flm-serve.service";
        };
        audio = {
          # Accidental taps are dropped without a notification
          min_duration_ms = 300;
          # A stuck key stops recording here and transcribes what it has
          max_duration_secs = 60;
        };
        typing = {
          # "clipboard" pastes with ctrl+v instead, which is wrong in terminals
          method = "type";
          trailing_space = true;
        };
        feedback = {
          # Only failures get a popup; the "Listening…"/"Transcribing…" progress
          # notifications were noise in swaync
          notifications = true;
          progress_notifications = false;
        };
        /*
        Voice commands. A rule fires only when the whole dictation is one of
        its phrases, compared without case, punctuation, umlauts and the
        spaces between words ("Work space drei." is "Workspace 3"). Nothing
        is guessed: a spelling whisper keeps producing for a phrase is listed
        as a phrase of its own. A phrase that is an ordinary thing to dictate
        on its own does not belong here: "Right.", "nach links" and "Workspace
        10" are typed as usual. Each rule runs voice-command (scripts/); when
        that fails, the daemon shows its stderr line in a "Voice command
        “NAME” failed" notification.
        */
        commands = mkIf cfg.voiceCommands.enable {
          # The default list, spelt out: a bare "{domain}" also fires on the
          # few names people dictate that end in one of these ("ASP.NET")
          tlds = ["com" "org" "net" "de" "eu" "at" "ch" "uk" "io" "dev" "app" "ai" "tv" "info"];
          rules =
            {
              weather = {
                phrases = ["Wetter" "Weather" "Whether" "Wetterbericht" "Weather report" "Wettervorhersage" "Weather forecast"];
                run = run ["weather"];
              };
            }
            /*
            "Hey Computer, wie spät ist es?": everything after the greeting
            goes to hey-computer on stdin, which hands it to its daemon and
            returns at once; the answer comes as a notification or a window.
            The greetings are the ones whisper makes of it and that nobody
            starts an ordinary dictation with (no "Mein Computer", nor "Home
            Computer", which the matcher also hears in "Homecomputer").
            */
            // optionalAttrs config.programs.configured.hey-computer.enable {
              assistant = {
                kind = "prefix";
                phrases = [
                  "Hey Computer"
                  "Hay Computer"
                  "Hei Computer"
                  "Hej Computer"
                  "Ey Computer"
                  "Pay Computer"
                  "Hi Computer"
                  "Hai Computer"
                  "Herr Computer"
                  "Hey Komputer"
                  "Ey Komputer"
                  "Hi Komputer"
                  "Hey Computa"
                  "Hey Puter"
                  "Ey Puter"
                  "Ai Puter"
                  "Hei Puter"
                  "Hay Puter"
                  "Hey Pewter"
                  "Ey Pewter"
                  "Hei Pewter"
                  "Hay Pewter"
                  "Hey Pjuter"
                  "Hey Puder"
                  "Hey Putta"
                ];
                run = [(getExe config.programs.hey-computer.package) "ask" "--voice"];
              };
              speak_on = {
                phrases = [
                  "Spoken answers on"
                  "Voice answers on"
                  "Sprachausgabe an"
                  "Sprachausgabe ein"
                ];
                run = [(getExe config.programs.hey-computer.package) "speak" "on"];
              };
              speak_off = {
                phrases = [
                  "Spoken answers off"
                  "Voice answers off"
                  "Sprachausgabe aus"
                ];
                run = [(getExe config.programs.hey-computer.package) "speak" "off"];
              };
              speak_toggle = {
                phrases = [
                  "Toggle spoken answers"
                  "Toggle voice answers"
                  "Sprachausgabe umschalten"
                ];
                run = [(getExe config.programs.hey-computer.package) "speak" "toggle"];
              };
            }
            // optionalAttrs (host.windowManager == "hyprland") (
              {
                browser = {
                  phrases = [
                    "Browser"
                    "Brauser"
                    "Web Browser"
                    "Internet"
                    "Open Browser"
                    "Open the Browser"
                    "Öffne Browser"
                    "Öffne den Browser"
                    "Browser öffnen"
                  ];
                  run = run ["browser"];
                };
                # The keybinds stop at 9, so does this: "Workspace 10" is typed
                workspace = {
                  phrases = [
                    "Workspace {n:1-9}"
                    "Workspace Nummer {n:1-9}"
                    "Workspace number {n:1-9}"
                    "Arbeitsbereich {n:1-9}"
                    "Arbeitsfläche {n:1-9}"
                  ];
                  run = run ["workspace" "{n}"];
                };
                # Never a bare direction ("Right." is a reply), nor "nach links"
                # or "go right", which are directions too
                left = {
                  phrases = [
                    "Workspace links"
                    "Workspace nach links"
                    "Workspace left"
                    "Arbeitsbereich links"
                    "linker Workspace"
                    "left Workspace"
                    "vorheriger Workspace"
                    "previous Workspace"
                  ];
                  run = run ["left"];
                };
                right = {
                  phrases = [
                    "Workspace rechts"
                    "Workspace nach rechts"
                    "Workspace right"
                    "Arbeitsbereich rechts"
                    "rechter Workspace"
                    "right Workspace"
                    "nächster Workspace"
                    "next Workspace"
                  ];
                  run = run ["right"];
                };
                site = {
                  phrases = [
                    "{domain}"
                    "open {domain}"
                    "öffne {domain}"
                    "go to {domain}"
                    "gehe zu {domain}"
                    "geh zu {domain}"
                  ];
                  run = run ["site" "{domain}"];
                };
              }
              // optionalAttrs (apps ? whatsapp) {
                whatsapp = {
                  phrases = ["WhatsApp" "Watsapp" "Whatsap" "Open WhatsApp" "Öffne WhatsApp" "WhatsApp öffnen"];
                  run = run ["whatsapp"];
                };
              }
              // optionalAttrs (apps ? obsidian) {
                # The app on workspace 3, not the notes in Neovim on F11
                obsidian = {
                  phrases = ["Obsidian" "Obsidien" "Opsidian" "Open Obsidian" "Öffne Obsidian" "Obsidian öffnen"];
                  run = run ["obsidian"];
                };
              }
            );
        };
      };
    };

    # PipeWire WebRTC echo-cancellation drop-in for always-on wakeword capture.
    # priority.session = 500 keeps WirePlumber from promoting it to the global default mic.
    xdg.configFile."pipewire/pipewire.conf.d/60-echo-cancel.conf" = mkIf cfg.wake.enable {
      text = ''
        context.modules = [
          {
            name = libpipewire-module-echo-cancel
            args = {
              library.name = aec/libspa-aec-webrtc
              monitor.mode = true
              audio.rate = 16000
              aec.args = "analog_gain_control=0 digital_gain_control=0 noise_suppression=1 extended_filter=1 delay_agnostic=1"
              sink.props = {
                node.name = "hey_computer_aec.sink"
                audio.channels = 2
                audio.position = [ FL FR ]
                ${optionalString (cfg.wake.aecSinkNode != null) ''target.object = "${cfg.wake.aecSinkNode}"''}
              }
              capture.props = {
                node.name = "hey_computer_aec.capture"
                application.name = "hey-computer-wake"
                audio.channels = 1
                ${optionalString (cfg.wake.micNode != null) ''target.object = "${cfg.wake.micNode}"''}
                node.passive = true
                node.dont-reconnect = false
              }
              source.props = {
                node.name = "hey_computer_aec.source"
                node.description = "Microphone (Echo-Cancelled)"
                media.class = "Audio/Source"
                audio.channels = 1
                priority.session = 500
              }
            }
          }
        ]
      '';
    };

    # Debug level logs every start/stop the daemon receives, including the ones
    # it ignores, which is what shows whether a key release ever reached it.
    systemd.user.services.npu-dictate = {
      Unit.X-Restart-Triggers =
        ["${config.xdg.configFile."npu-dictate/config.toml".source}"]
        ++ optional cfg.wake.enable "${config.xdg.configFile."pipewire/pipewire.conf.d/60-echo-cancel.conf".source}"
        ++ optional (cfg.wake.enable && ageSecrets ? npu-dictate-hey-computer) "${ageSecrets.npu-dictate-hey-computer.file}"
        ++ optional (cfg.wake.enable && ageSecrets ? npu-dictate-hey-puter) "${ageSecrets.npu-dictate-hey-puter.file}"
        ++ optional (cfg.wake.enable && ageSecrets ? npu-dictate-voiceprint) "${ageSecrets.npu-dictate-voiceprint.file}";
      Service.Environment = [
        "RUST_LOG=npu_dictate=debug,info"
      ];
    };
  });
}
