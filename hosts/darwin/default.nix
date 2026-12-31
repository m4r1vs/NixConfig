{
  lib,
  config,
  systemArgs,
  self,
  ...
}:
with lib; let
  cfg = config.configured.darwin;
in {
  imports = [
    ./modules
  ];
  options.configured.darwin = {
    enable = mkEnableOption "Enable darwin specific stuff.";
  };
  config = mkIf cfg.enable {
    users.users.${systemArgs.username} = {
      home = "/Users/${systemArgs.username}";
      openssh.authorizedKeys.keys = [
        # Allmighty SSH key
        "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIIN6sMTjk1LAXVX9qRKsB3VgsfqCfcJSeosgoYWTgSHW"
      ];
    };
    nix.enable = true;

    homebrew = {
      enable = true;
      onActivation = {
        autoUpdate = true;
        upgrade = true;
        cleanup = "zap";
        extraFlags = [
          "--force-cleanup"
        ];
      };
      brews = [
        /*
        CLI apps to install using brew
        */
        "ghidra" # Disassembler and reverse engineering tool
        "mole" # CLI to free up disk space
        "zig" # zig programming language
      ];
      casks = [
        /*
        GUI apps to install using brew
        */
        "1password" # Password manager
        "blender" # 3D Modelling
        "discord" # Team chat
        "finetune" # Music Mixer
        "google-drive" # Cloud storage
        "google-gemini" # Gemini desktop app
        "helium-browser" # Web browser
        "kde-connect" # Sync phone with Mac
        "keycastr" # Show keystrokes on screen
        "linearmouse" # Smooth mouse acceleration
        "macs-fan-control" # View and control fan speeds
        "obs" # Screen recording and streaming
        "signal" # Encrypted messaging
        "slack" # Work Messages
        "spotify" # Music streaming
        "steam" # Game Library
        "stremio" # Streaming media center
        "utm" # VMs
      ];
      masApps = {
        /*
        App Store apps to install by their numeric ID.
        Find apps by sharing them from the App Store and looking at the URL.
        */
        Remarkable = 1276493162; # reMarkable tablet companion app
        WhatsApp = 310633997; # WhatsApp
        Xcode = 497799835; # Apple IDE
      };
    };

    power = {
      restartAfterFreeze = true;
      sleep = {
        allowSleepByPowerButton = true;
        computer = 15;
        display = 10;
        harddisk = 10;
      };
    };

    networking.applicationFirewall = {
      enable = true;
      enableStealthMode = false;
      blockAllIncoming = false;
      allowSigned = true; # built-in signed software may receive connections
      allowSignedApp = true; # downloaded signed software too
    };

    system = {
      configurationRevision = self.rev or self.dirtyRev or null;
      stateVersion = 7;
      primaryUser = systemArgs.username;
      defaults = {
        LaunchServices.LSQuarantine = false; # Disable "This file was downloaded from the internet" warning
        WindowManager = {
          AppWindowGroupingBehavior = true;
          EnableStandardClickToShowDesktop = false;
          EnableTilingByEdgeDrag = false;
          EnableTilingOptionAccelerator = false;
          EnableTopTilingByEdgeDrag = false;
          GloballyEnabled = false; # Disable macOS's built in tiling, since it conflicts with yabai
          StandardHideDesktopIcons = true;
          StandardHideWidgets = false;
          AutoHide = true; # Stage Manager: hide the strip of recent apps
          HideDesktop = true;
          EnableTiledWindowMargins = false;
          StageManagerHideWidgets = false;
        };
        dock = {
          # home-manager apps are pinned via their stable copy, not the store path
          persistent-apps = let
            hm = config.home-manager.users.${systemArgs.username};
          in
            import ./data/dock-apps.nix
            "${hm.home.homeDirectory}/${hm.targets.darwin.copyApps.directory}";
          persistent-others = [
            {
              folder = {
                path = "/Users/${systemArgs.username}/Downloads";
                arrangement = "date-added";
                displayas = "folder";
                showas = "automatic";
              };
            }
          ];
          show-process-indicators = true;
          expose-animation-duration = 0.3;
          appswitcher-all-displays = true;
          autohide = true;
          autohide-delay = 0.0;
          expose-group-apps = false;
          largesize = 48;
          launchanim = true;
          magnification = true;
          mineffect = "genie";
          minimize-to-application = true;
          mru-spaces = false;
          orientation = "bottom";
          show-recents = false;
          showAppExposeGestureEnabled = false;
          showDesktopGestureEnabled = false;
          showLaunchpadGestureEnabled = false;
          showMissionControlGestureEnabled = true;
          static-only = false;
          tilesize = 38;
          wvous-bl-corner = 1; # Hot corner (bottom left) -- disable
          wvous-br-corner = 1; # Hot corner (bottom right) -- disable
          wvous-tl-corner = 1; # Hot corner (top left) -- disable
          wvous-tr-corner = 1; # Hot corner (top right) -- disable
        };
        trackpad = {
          Clicking = false;
          TrackpadRightClick = true;
          FirstClickThreshold = 0;
          SecondClickThreshold = 2;
          ActuateDetents = true; # haptic feedback
          ActuationStrength = 1; # silent clicking off
          ForceSuppressed = false; # force click on
          Dragging = false;
          DragLock = false;
          TrackpadThreeFingerDrag = false;
          TrackpadThreeFingerTapGesture = 0; # look up: off
          TrackpadThreeFingerHorizSwipeGesture = 2; # swipe between full-screen apps
          TrackpadThreeFingerVertSwipeGesture = 2; # Mission Control / App Exposé
          TrackpadFourFingerHorizSwipeGesture = 2;
          TrackpadFourFingerVertSwipeGesture = 2;
          TrackpadFourFingerPinchGesture = 0; # Launchpad pinch: off
          TrackpadTwoFingerDoubleTapGesture = true; # smart zoom
          TrackpadTwoFingerFromRightEdgeSwipeGesture = 3; # Notification Center
          TrackpadPinch = true;
          TrackpadRotate = true;
          TrackpadMomentumScroll = true;
          TrackpadCornerSecondaryClick = 0;
        };
        magicmouse.MouseButtonMode = "TwoButton";
        finder = {
          _FXShowPosixPathInTitle = true; # Show full POSIX path
          _FXSortFoldersFirst = true; # Show folders first when sorting
          _FXEnableColumnAutoSizing = true; # Resize columns to fit filenames
          AppleShowAllExtensions = true; # Show file extensions
          AppleShowAllFiles = true; # Show hidden files by default
          CreateDesktop = true; # When no window is focus, focus Finder (if false, yabai breaks a bit)
          FXDefaultSearchScope = "SCcf"; # Search current folder
          FXEnableExtensionChangeWarning = false; # Do not warn when changing file extension
          FXPreferredViewStyle = "Nlsv"; # Default to list view
          FXRemoveOldTrashItems = true; # Auto remove trash after 30 days
          ShowPathbar = true; # Show path breadcrumbs in finder windows
          ShowStatusBar = true; # Show status bar at bottom of finder windows with item/disk space stats
          NewWindowTarget = "Home";
          ShowExternalHardDrivesOnDesktop = true;
          ShowHardDrivesOnDesktop = false;
          ShowRemovableMediaOnDesktop = true;
        };
        desktopservices = {
          DSDontWriteNetworkStores = true; # no .DS_Store on network shares
          DSDontWriteUSBStores = true; # nor on USB drives
        };
        NSGlobalDomain = {
          "com.apple.keyboard.fnState" = true;
          "com.apple.mouse.tapBehavior" = null;
          "com.apple.swipescrolldirection" = true;
          "com.apple.trackpad.scaling" = 2.5; # tracking speed
          "com.apple.trackpad.forceClick" = true;
          "com.apple.springing.enabled" = true; # spring-loaded folders
          "com.apple.springing.delay" = 0.5;
          "com.apple.sound.beep.feedback" = 0; # no feedback sound on volume change
          "com.apple.sound.beep.volume" = 0.6;
          AppleIconAppearanceTheme = "RegularAutomatic";
          AppleInterfaceStyleSwitchesAutomatically = true; # light/dark follows time of day
          AppleReduceDesktopTinting = false;
          AppleEnableMouseSwipeNavigateWithScrolls = false;
          AppleEnableSwipeNavigateWithScrolls = true;
          AppleScrollerPagingBehavior = true; # click in scroll bar jumps to the spot
          AppleShowScrollBars = "Automatic";
          AppleSpacesSwitchOnActivate = true;
          AppleWindowTabbingMode = "manual";
          InitialKeyRepeat = 25;
          KeyRepeat = 2;
          NSAutomaticCapitalizationEnabled = false;
          NSAutomaticDashSubstitutionEnabled = true;
          NSAutomaticInlinePredictionEnabled = true;
          NSAutomaticPeriodSubstitutionEnabled = false;
          NSAutomaticQuoteSubstitutionEnabled = true;
          NSAutomaticSpellingCorrectionEnabled = false;
          NSAutomaticWindowAnimationsEnabled = true;
          NSDocumentSaveNewDocumentsToCloud = false;
          NSNavPanelExpandedStateForSaveMode = true;
          NSNavPanelExpandedStateForSaveMode2 = true;
          NSScrollAnimationEnabled = true;
          NSStatusItemSelectionPadding = 4;
          NSStatusItemSpacing = 10;
          NSTableViewDefaultSizeMode = 1;
          NSUseAnimatedFocusRing = true;
          NSWindowResizeTime = 0.1;
          NSWindowShouldDragOnGesture = true;
          PMPrintingExpandedStateForPrint = true;
          PMPrintingExpandedStateForPrint2 = true;
          _HIHideMenuBar = false;
        };
        universalaccess = {
          closeViewScrollWheelToggle = true; # Scroll while holding ctrl to zoom
          mouseDriverCursorSize = 1.1;
        };
        screencapture = {
          location = "/Users/${systemArgs.username}/Screencaptures";
          show-thumbnail = false;
          target = "file";
          type = "jpg";
          save-selections = false;
        };
        menuExtraClock = {
          ShowSeconds = true;
          ShowDate = 1; # always
          ShowDayOfWeek = false;
          ShowAMPM = true;
          IsAnalog = false;
          FlashDateSeparators = false;
        };
        hitoolbox.AppleFnUsageType = "Show Emoji & Symbols"; # Globe key
        loginwindow = {
          GuestEnabled = false;
          SHOWFULLNAME = false;
        };
        spaces.spans-displays = false; # displays have separate Spaces
        SoftwareUpdate.AutomaticallyInstallMacOSUpdates = false;
        controlcenter = {
          AirDrop = false;
          BatteryShowPercentage = false;
          Bluetooth = true;
          Display = false;
          FocusModes = false;
          NowPlaying = false;
          Sound = true;
        };
        # Settings without a typed nix-darwin option
        CustomUserPreferences = let
          trackpad = {
            TrackpadFiveFingerPinchGesture = 0;
            HIDScrollZoomModifierMask = 262144; # ctrl: zoom by scrolling (closeViewScrollWheelToggle)
          };
          mouse = {
            MouseButtonDivision = 55;
            MouseOneFingerDoubleTapGesture = 0;
            MouseTwoFingerDoubleTapGesture = 0;
            MouseTwoFingerHorizSwipeGesture = 1;
          };
        in {
          NSGlobalDomain = {
            AppleKeyboardUIMode = 1; # the typed option only accepts 0/2/3
            AppleAccentColor = 1; # orange
            AppleHighlightColor = "0.364179 0.513874 0.321801 Other";
            AppleIconAppearanceTintColor = "Other";
            AppleIconAppearanceCustomTintColor = "0.788100 1.000000 0.807954 0.531290";
            NSGlassTintAmount = 0.024;
            AppleActionOnDoubleClick = "None"; # double-clicking a title bar does nothing
            AppleMiniaturizeOnDoubleClick = false;
            AppleMenuBarVisibleInFullscreen = false;
            CGDisableCursorLocationMagnification = true; # shake to locate: off
            NSCloseAlwaysConfirmsChanges = true; # ask to keep changes when closing documents
            NSQuitAlwaysKeepsWindows = false; # do not restore windows when reopening apps
            WebAutomaticSpellingCorrectionEnabled = true;
            shouldShowRSVPDataDetectors = false;
            SSPreferencesVisualLookUpInSSSEnabled = true;
            NSPreferredWebServices.NSWebServicesProviderWebSearch = {
              NSDefaultDisplayName = "Google";
              NSProviderIdentifier = "com.google.www";
            };
            "com.apple.mouse.scaling" = 0.875;
            "com.apple.mouse.linear" = true; # no pointer acceleration (LinearMouse refines per device)
            "com.apple.trackpad.scrolling" = 3.0;
            "com.apple.sound.beep.sound" = "/System/Library/Sounds/Ping.aiff";
            "com.apple.sound.beep.flash" = 0;
          };
          "com.apple.dock" = {
            "workspaces-auto-swoosh" = true; # Force automatic space switching when cmd-tabbing
            enterMissionControlByTopWindowDrag = true;
          };
          "com.apple.WindowManager" = {
            "AnimationSpeed" = 2.0;
          };
          "com.apple.finder".WarnOnEmptyTrash = false;
          "com.apple.symbolichotkeys".AppleSymbolicHotKeys = import ./data/symbolic-hotkeys.nix;
          "com.apple.HIToolbox".AppleEnabledInputSources = [
            {
              "Bundle ID" = "com.apple.CharacterPaletteIM";
              InputSourceKind = "Non Keyboard Input Method";
            }
            {
              InputSourceKind = "Keyboard Layout";
              "KeyboardLayout ID" = 0;
              "KeyboardLayout Name" = "U.S.";
            }
            {
              "Bundle ID" = "com.apple.PressAndHold";
              InputSourceKind = "Non Keyboard Input Method";
            }
          ];
          "com.apple.TextInputMenu".visible = false; # no input menu in the menu bar
          "com.apple.AppleMultitouchTrackpad" = trackpad;
          "com.apple.driver.AppleBluetoothMultitouch.trackpad" = trackpad;
          "com.apple.AppleMultitouchMouse" = mouse;
          "com.apple.driver.AppleBluetoothMultitouch.mouse" = mouse;
          "com.apple.screencapture" = {
            # The legacy `target` key above covers files; current macOS splits it up
            target-screenshot = "clipboard";
            target-screenrecording = "file";
            location-screenrecording = "/Users/${systemArgs.username}/Screencaptures";
            style = "selection";
            video = false;
          };
          "com.apple.controlcenter".AutoHideMenuBarOption = 2;
          "com.apple.loginwindow".TALLogoutSavesState = false; # do not reopen windows at login
          "com.apple.sharingd".DiscoverableMode = "Everyone"; # AirDrop
          "com.apple.Spotlight" = {
            EnabledPreferenceRules = [
              "System.iphoneApps"
              "Domain.SOURCE"
              "System.documents"
              "Domain.IMAGES"
              "Domain.MOVIES"
              "Domain.MUSIC"
              "Domain.MENU_OTHER"
              "Domain.PDF"
              "Domain.PRESENTATIONS"
              "Domain.SPREADSHEETS"
              "com.amazon.aiv.AIVApp"
              "com.apple.news"
              "com.apple.Safari"
            ];
            DisabledUTTypes = import ./data/spotlight-disabled-types.nix;
            DisabledBundlesFromSiriTCC = ["com.amazon.aiv.AIVApp" "com.apple.Safari" "com.apple.news"];
            PasteboardHistoryEnabled = true; # clipboard history in Spotlight
            PasteboardHistoryTimeout = 604800; # 7 days
          };
          # Disable press-and-hold action in these apps
          "md.obsidian" = {
            "ApplePressAndHoldEnabled" = false;
          };
        };
        # Machine-wide preferences, written as root
        CustomSystemPreferences = {
          "/Library/Preferences/com.apple.SoftwareUpdate" = {
            AutomaticDownload = true;
            ConfigDataInstall = true;
            CriticalUpdateInstall = true;
          };
          "/Library/Preferences/com.apple.commerce".AutoUpdate = true; # App Store app updates
        };
      };
      startup.chime = false;
      keyboard = {
        enableKeyMapping = true;
        remapCapsLockToEscape = true;
        swapLeftCtrlAndFn = true;
      };
      # Swap left Option and Command on the built-in keyboard only, so its bottom row
      # reads Ctrl, Fn, SUPER (left Command, see modules/yabai.nix), Alt like the
      # laptops running Hyprland. swapLeftCommandAndLeftAlt would also swap them on
      # external keyboards, which have that order already. A device's mapping replaces
      # the global one set just before, so it repeats that one's entries.
      activationScripts.keyboard.text = let
        leftAlt = 30064771298;
        leftCommand = 30064771299;
        swap = src: dst: {
          HIDKeyboardModifierMappingSrc = src;
          HIDKeyboardModifierMappingDst = dst;
        };
        builtIn = {
          "Built-In" = 1;
          PrimaryUsagePage = 1;
          PrimaryUsage = 6;
        };
        mapping = config.system.keyboard.userKeyMapping ++ [(swap leftAlt leftCommand) (swap leftCommand leftAlt)];
      in
        mkAfter ''
          hidutil property --matching '${builtins.toJSON builtIn}' --set '{"UserKeyMapping":${builtins.toJSON mapping}}' > /dev/null
        '';
    };

    programs = {
      nix-index.enable = true;
      _1password.enable = true; # CLI only, GUI is best installed directly from 1pw
    };

    services = {
      openssh = {
        enable = true; # Remote Login
        extraConfig = ''
          PasswordAuthentication no
          KbdInteractiveAuthentication no
          PermitRootLogin no
          # Avoid OpenSSH 10.1+ default `IPQoS ef cs0` (DSCP EF -> WMM AC_VO / TID 6),
          # which stalls incoming SSH at banner exchange when MT7922 TID 6 desyncs.
          IPQoS none
        '';
      };
      netbird.enable = true; # VPN daemon (log in once with `netbird up`)
      configured = {
        yabai.enable = true;
        startup-apps.enable = true;
        spotlight = let
          home = "/Users/${systemArgs.username}";
        in {
          enable = true;
          # Code, VMs, games, app data and caches: large, constantly changing, never searched
          exclusions =
            map (dir: "${home}/${dir}") [
              "Projects"
              "NixConfig"
              "ad-video-bench"
              "go"
              ".colima"
              ".lima"
              "Virtual Machines.localized"
              "Documents/UTMs"
              # App internals (caches alone hold tens of thousands of indexed files); includes Steam
              "Library/Application Support"
              "Library/Caches"
              ".cache"
              ".npm"
              ".bun"
              ".cargo"
              ".rustup"
              ".local"
              ".claude"
              ".gemini"
            ]
            ++ ["/opt/homebrew"];
        };
        caffeinate.enable = true;
        night-shift.enable = true;
      };
    };

    # The netbird module sets NB_CONFIG=/var/lib/netbird/config.json, which netbird
    # reads as the default profile path. Leave it unset so the existing profile
    # (/var/lib/netbird/default.json) keeps its peer identity and login.
    launchd.daemons.netbird.serviceConfig.EnvironmentVariables = mkForce {
      NB_LOG_FILE = "console";
    };

    /*
    Enable auth for sudo using TouchID (also inside TMUX by reattaching)
    */
    security.pam.services.sudo_local = {
      touchIdAuth = true;
      reattach = true;
    };

    system.activationScripts.postActivation.text = ''
      # Apply changed keyboard shortcuts without logging out
      sudo -u ${systemArgs.username} /System/Library/PrivateFrameworks/SystemAdministration.framework/Resources/activateSettings -u
      # power.sleep.computer only reaches the AC profile; match it on battery
      pmset -b sleep ${toString config.power.sleep.computer}
      # Rosetta 2 (x86_64 apps and installers)
      if [ ! -f /Library/Apple/usr/libexec/oah/libRosettaRuntime ]; then
        softwareupdate --install-rosetta --agree-to-license
      fi
    '';

    home-manager.users.${systemArgs.username} = {
      config,
      lib,
      pkgs,
      ...
    }: {
      targets.darwin = {
        defaults = {
          NSGlobalDomain = {
            AppleLanguages = ["en-US"];
            AppleLocale = "en_US@rg=dezzzz"; # English, region Germany
          };
          "com.lujjjh.LinearMouse" = {
            autoSwitchToActiveDevice = true;
            menuBarVisibilityMode = "\"never\"";
            showInDock = false;
            showInMenuBar = false;
            SUAutomaticallyUpdate = false;
            SUEnableAutomaticChecks = false;
          };
          "art.ginzburg.MiddleClick".tapToClick = false;
          "io.github.keycastr" = {
            selectedVisualizer = "Svelte";
            "default.allKeys" = true;
            "default.allModifiedKeys" = false;
            "default.commandKeysOnly" = false;
            "default.fontSize" = 31.45;
            "mouse.displayOption" = 0;
            SUEnableAutomaticChecks = false;
          };
          "com.crystalidea.macsfancontrol" = {
            ActivePreset = "Predefined:0"; # automatic
            DockIcon = false;
            Fahrenheit = 0;
            menubarIcon = 2;
            menubarTwoLines = 0;
            PreciseTemperature = 0;
            ShowDrives = 1;
            ShowDrivesExternal = 0;
            ShowEGpuTemp = 0;
            trayFan = -1;
            traySensor = "cpu_core_average";
          };
        };
        # Per-machine (ByHost) preferences, rewritten for the hardware on activation
        currentHostDefaults = {
          NSGlobalDomain = let
            remap = src: dst: {
              HIDKeyboardModifierMappingSrc = src;
              HIDKeyboardModifierMappingDst = dst;
            };
            capsLock = 30064771129;
            escape = 30064771113;
            leftCtrl = 30064771296;
            rightCtrl = 30064771300;
            fn = 1095216660483;
            globe = 280379760050179;
          in {
            # Built-in keyboard (System Settings > Keyboard > Modifier Keys)
            "com.apple.keyboard.modifiermapping.0-0-0" = [
              (remap leftCtrl leftCtrl)
              (remap fn rightCtrl)
              (remap rightCtrl rightCtrl)
              (remap globe leftCtrl)
              (remap capsLock escape)
            ];
            # Anne Pro 2 (vendor 0x04D9, product 0xA293)
            "com.apple.keyboard.modifiermapping.1241-41619-0" = [
              (remap leftCtrl fn)
              (remap globe leftCtrl)
              (remap fn rightCtrl)
              (remap capsLock capsLock)
              (remap rightCtrl fn)
            ];
          };
          "com.apple.controlcenter" = {
            AirplayReceiverAdvertising = 1;
            AirplayReceiverEnabled = true;
            BatteryShowEnergyMode = 1;
            KeyboardBrightness = 8;
            ScreenMirroring = 2;
            ShowSuggestions = true;
            Siri = 8;
            Spotlight = 8;
            VoiceControl = 8;
            VPN = 2;
            Weather = 2;
          };
          "com.apple.Spotlight".MenuItemHidden = true;
          "com.apple.screensaver" = {
            idleTime = 300;
            showClock = true;
          };
        };
      };

      home.activation = {
        # Per-device acceleration and scrolling. The repo copy seeds the device
        # schemes (a new Mac gets every device); afterwards LinearMouse's own edits
        # win, because `schemes` is an array and a static-wins merge would drop
        # devices added in the app. Schemes without `if` (all devices: the side
        # button + wheel chords mirroring Hyprland) belong to Nix and always lead
        # the array. Schemes merge field by field, so `buttons.mappings` set on a
        # device in the app would override them for that device.
        linearmouse = lib.hm.dag.entryAfter ["linkGeneration"] (lib.hm.generators.mkImpureConfigMerger {
          inherit pkgs;
          format = "json";
          empty = "{}";
          jqOperation = ''
            ($static * $dynamic)
            | .schemes = ($static.schemes | map(select(has("if") | not)))
              + ((.schemes // []) | map(select(has("if"))))
          '';
          path = "${config.home.homeDirectory}/.config/linearmouse/linearmouse.json";
          staticSettings = ./data/linearmouse.json;
        });
        # Default handlers (infat in nixpkgs 26.11 crashes: NSWorkspace is missing).
        # Warn instead of failing, e.g. before Zen is registered on a fresh Mac.
        defaultApps = lib.hm.dag.entryAfter ["writeBoundary"] ''
          for handler in "app.zen-browser.zen http" "app.zen-browser.zen https" "com.apple.mail mailto"; do
            # shellcheck disable=SC2086
            run ${pkgs.duti}/bin/duti -s $handler || warnEcho "duti could not set $handler"
          done
        '';
      };
    };
  };
}
