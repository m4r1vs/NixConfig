{
  lib,
  config,
  pkgs,
  systemArgs,
  ...
}:
with lib; let
  cfg = config.configured.desktop;
  inherit (config.configured.host) isX86 isDev;
  rootIsBtrfs = (config.fileSystems."/".fsType or "") == "btrfs";
  # Invoked by earlyoom (-N) only once after a process is actually killed, never on
  # SIGTERM timeout failures. Uses full store paths for compatibility with earlyoom's
  # DynamicUser=true / ProtectSystem=strict / RestrictAddressFamilies=AF_UNIX sandbox.
  earlyoomKillHook = pkgs.writeShellScript "earlyoom-kill-hook" ''
    set -euo pipefail
    pid="''${EARLYOOM_PID:-unknown}"
    uid="''${EARLYOOM_UID:-unknown}"
    name="''${EARLYOOM_NAME:-unknown}"
    cmdline="''${EARLYOOM_CMDLINE:-}"
    cmdline="''${cmdline//$'\n'/ }"
    cmdline="''${cmdline//$'\r'/ }"
    ${pkgs.util-linux}/bin/logger -t earlyoom-kill \
      "pid=$pid uid=$uid name=$name cmdline=$cmdline" || true
    ${pkgs.dbus}/bin/dbus-send --system --type=signal \
      / net.nuetzlich.SystemNotifications.Notify \
      string:"earlyoom" \
      string:"Killed $name (PID $pid) to recover memory" || true
  '';
in {
  options.configured = {
    # Deprecated no-op kept temporarily so downstream hosts (e.g. yannix)
    # setting `configured.i3.scaling` continue to evaluate until updated.
    i3.scaling = mkOption {
      type = types.number;
      default = 1;
      description = "Deprecated no-op (i3 removed); kept temporarily for downstream host compatibility.";
    };
    desktop = {
      enable = mkEnableOption "Enable a Desktop Environment";
      windowManagers = {
        hyprland = {
          enable = mkEnableOption "Enable Hyprland";
          default = mkOption {
            type = types.bool;
            default = true;
            description = "Make Hyprland the default";
          };
        };
        # Deprecated no-ops kept temporarily so downstream hosts (e.g. yannix)
        # setting `i3.enable` / `gamescope.enable` continue to evaluate until updated.
        i3 = {
          enable = mkOption {
            type = types.bool;
            default = false;
            description = "Deprecated no-op (i3 specialisation removed); kept temporarily for downstream host compatibility.";
          };
          default = mkOption {
            type = types.bool;
            default = false;
            description = "Deprecated no-op (i3 specialisation removed); kept temporarily for downstream host compatibility.";
          };
        };
        gamescope = {
          enable = mkOption {
            type = types.bool;
            default = false;
            description = "Deprecated no-op (gamescope specialisation replaced by Hyprland Game Mode); kept temporarily for downstream host compatibility.";
          };
          default = mkOption {
            type = types.bool;
            default = false;
            description = "Deprecated no-op (gamescope specialisation replaced by Hyprland Game Mode); kept temporarily for downstream host compatibility.";
          };
        };
      };
    };
  };
  config = mkIf cfg.enable {
    assertions = [
      {
        assertion = cfg.windowManagers.hyprland.default -> cfg.windowManagers.hyprland.enable;
        message = "Hyprland is set as default but not enabled.";
      }
    ];

    programs.keypress-visualizer = {
      enable = true;
      settings = {
        mappings = {
          LEFTCTRL = "CTRL";
          RIGHTCTRL = "CTRL";
        };
        appearance = {
          font_size = 52;
          anchor = "top";
          max_keys = 2;
        };
      };
    };

    # NixOS 26.11 requires security.wrappers targets to be ELF executables, whereas
    # keypress-visualizer-rust currently wraps its binary with a bash makeWrapper script.
    # Drop once github:m4r1vs/keypress-visualizer-rust switches to makeBinaryWrapper.
    security.wrappers.keypress-visualizer-rust.source = let
      kvPkg = config.programs.keypress-visualizer.package;
    in
      lib.mkForce "${pkgs.runCommand "keypress-visualizer-rust-elf-wrapper" {
          nativeBuildInputs = [pkgs.makeBinaryWrapper];
        } ''
          makeBinaryWrapper "${kvPkg}/bin/.keypress-visualizer-rust-wrapped" "$out" \
            --set KEYPRESS_VISUALIZER_CONFIG "${kvPkg}/share/keypress-visualizer-rust/default_config.toml"
        ''}";

    configured = {
      limine.enable = true;
      system-sounds.enable = true;
      mdns.enable = mkDefault true;
      hyprland.enable = cfg.windowManagers.hyprland.enable && cfg.windowManagers.hyprland.default;
    };

    services = {
      configured = {
        kmscon.enable = true;
        auto-upgrade.enable = mkDefault true;
        # Lets the firmware notification install updates and restart
        firmware-update.enable = mkDefault config.services.fwupd.enable;
      };

      /*
      Touchpad support
      */
      libinput = {
        enable = true;
        touchpad = {
          tapping = true;
          naturalScrolling = true;
          scrollMethod = "twofinger";
          disableWhileTyping = true;
        };
      };

      /*
      CUPS
      */
      printing = {
        enable = true;
        startWhenNeeded = true;
        # cups-browsed connects to cups.socket at boot and defeats startWhenNeeded;
        # keep CUPS socket-activated unless LAN printer auto-discovery is needed.
        browsed.enable = false;
        drivers = with pkgs; [
          brlaser
        ];
      };

      /*
      Audio
      */
      pipewire = {
        enable = true;
        pulse.enable = true;
        alsa.enable = true;
        alsa.support32Bit = true;
        # Let the graph follow the stream's rate family (CD/streaming at 44.1k, video at 48k, hi-res at 2x)
        # instead of resampling everything to 48k. Switches only while idle; devices that lack a rate resample.
        extraConfig.pipewire."10-clock-rates"."context.properties" = {
          "default.clock.allowed-rates" = [44100 48000 88200 96000];
        };
        wireplumber = {
          enable = true;
          extraConfig = {
            /*
            Output sink priority tiers (enforced together with 55-audio-sink-priority.conf):
              1. Bluetooth audio (2000) — wins over USB DACs and internal speakers
              2. USB audio DACs (1500)  — wins over internal speakers and HDMI/DP
              3. Internal speakers      — WirePlumber's default PCI analog priority (1009)
              4. HDMI / DisplayPort     — demoted to 600 so display audio never beats speakers
            WirePlumber's built-in defaults assign USB ALSA 1109 and BlueZ 1010, which inverts
            Bluetooth vs USB unless overridden here.
            */
            "50-audio-sink-priority" = {
              "monitor.bluez.rules" = [
                {
                  matches = [{"node.name" = "~bluez_output\\..*";}];
                  actions.update-props = {
                    "priority.session" = 2000;
                  };
                }
              ];
              "monitor.alsa.rules" = [
                {
                  matches = [
                    {"node.name" = "~alsa_output\\.usb-.*";}
                    {
                      "device.bus" = "usb";
                      "media.class" = "Audio/Sink";
                    }
                  ];
                  actions.update-props = {
                    "priority.session" = 1500;
                  };
                }
                {
                  matches = [{"node.name" = "~alsa_output\\..*\\.hdmi-.*";}];
                  actions.update-props = {
                    "priority.session" = 600;
                  };
                }
              ];
            };

            # Local bluetooth roles: a2dp_source = send audio to speakers,
            # hfp_ag = use headset microphones, bap_sink/bap_source = LE Audio
            # unicast playback + mic (LC3). Deliberately omits a2dp_sink
            # (receive audio from devices) — speakers that also advertise an
            # Audio Source UUID (e.g. Anker Soundcore Boost) otherwise grab
            # the AVDTP transport in the wrong direction and A2DP playback
            # fails with "Device or resource busy".
            # Leave bluez5.codecs unset so PipeWire keeps all compiled codecs
            # enabled (including HFP mSBC and LC3-SWB; a partial whitelist
            # filters them out and leaves HFP stuck on 8 kHz CVSD).
            "51-bluez-roles" = {
              "monitor.bluez.properties" = {
                "bluez5.roles" = ["a2dp_source" "hfp_ag" "bap_sink" "bap_source"];
                "bluez5.enable-sbc-xq" = true;
                "bluez5.enable-msbc" = true;
                "bluez5.enable-hw-volume" = true;
                "bluez5.a2dp.ldac.quality" = "auto";
              };
            };

            /*
            Thomann HAD-1 ("Living Room"): Tenor TE7022 USB Audio Class 1 bridge, full-speed (USB 1.1) only.
            Playback: 16 bit (388 B/ms) or 24 bit (582 B/ms) at 32/44.1/48/96 kHz, no hardware volume.
            Input: line-in or S/PDIF-in with the same formats.

            The xHCI reserves bandwidth per wMaxPacketSize. 24/96 playback runs fine on its own, but with the input
            open at 24 bit as well (pavucontrol meters every source) the pair does not fit: playback fails with
            "Not enough bandwidth" and plays silence. Default to output-only; if the input gets enabled, keep it at
            16 bit so it takes as little as possible.
            */
            "52-living-room-dac" = let
              device = "alsa_card.usb-THOMANN_HAD-1-01";
            in {
              "device.profile.priority.rules" = [
                {
                  matches = [{"device.name" = device;}];
                  actions.update-props.priorities = ["output:analog-stereo"];
                }
              ];
              "monitor.alsa.rules" = [
                {
                  matches = [{"device.name" = device;}];
                  actions.update-props = {
                    "device.description" = "Living Room";
                    "device.nick" = "Living Room";
                  };
                }
                {
                  matches = [{"node.name" = "~alsa_output.usb-THOMANN_HAD-1.*";}];
                  actions.update-props = {
                    "node.description" = "Living Room";
                    "node.nick" = "Living Room";
                    "audio.format" = "S24LE"; # packed 24 bit (S24_3LE), the device's only 24-bit format
                    "audio.rate" = 96000;
                  };
                }
                {
                  matches = [{"node.name" = "~alsa_input.usb-THOMANN_HAD-1.*";}];
                  actions.update-props = {
                    "node.description" = "Living Room Input";
                    "node.nick" = "Living Room Input";
                    "audio.format" = "S16LE";
                  };
                }
              ];
            };

            /*
            Cambridge Audio DacMagic 200M ("Desktop Stereo"): USB Audio Class 2, high-speed, asynchronous with a
            feedback endpoint. Playback only: 24 bit in 32-bit slots (S32_LE, what PipeWire picks by default) or
            16 bit at 44.1 to 768 kHz, plus native DSD on a separate altset. No Feature Unit, so volume is software.
            The USB ID database calls it "DacMagic Plus" (shared product ID), hence the rename.

            Over Bluetooth (v4.2 A2DP, 16-bit), the hardware advertises SBC (max bitpool 53, Dual Channel), classic
            aptX (352/384 kbps), and aptX-LL — no LDAC, aptX HD, or AAC. Prefer SBC-XQ (~504 kbps at 48 kHz Dual
            Channel, bitpool 39) over classic aptX for higher audio fidelity.
            */
            "53-desktop-stereo-dac" = {
              "device.profile.priority.rules" = [
                {
                  matches = [{"device.name" = "bluez_card.7C_96_D2_A0_7D_13";}];
                  actions.update-props.priorities = ["a2dp-sink-sbc_xq" "a2dp-sink"];
                }
              ];
              "monitor.alsa.rules" = [
                {
                  matches = [{"device.name" = "alsa_card.usb-CA_CA_DacMagic_200M_2.0-00";}];
                  actions.update-props = {
                    "device.description" = "Desktop Stereo";
                    "device.nick" = "Desktop Stereo";
                  };
                }
                {
                  matches = [{"node.name" = "~alsa_output.usb-CA_CA_DacMagic_200M_2.0-00.*";}];
                  actions.update-props = {
                    "node.description" = "Desktop Stereo";
                    "node.nick" = "Desktop Stereo";
                  };
                }
              ];
            };

            /*
            Anua Mic 900 ("Desktop Microphone"): C-Media USB Audio Class 1 bridge, full-speed. Capture only:
            16 bit mono at 8 to 48 kHz; 48 kHz is both its maximum and what WebRTC (Meet) runs at natively.
            Hardware gain -8 to +22.5 dB, mapped onto the PipeWire volume (100% = +22.5 dB).
            */
            "54-desktop-microphone" = {
              "monitor.alsa.rules" = [
                {
                  matches = [{"device.name" = "alsa_card.usb-Anua_Mic_900_Anua_Mic_900-00";}];
                  actions.update-props = {
                    "device.description" = "Desktop Microphone";
                    "device.nick" = "Desktop Microphone";
                  };
                }
                {
                  matches = [{"node.name" = "~alsa_input.usb-Anua_Mic_900_Anua_Mic_900-00.*";}];
                  actions.update-props = {
                    "node.description" = "Desktop Microphone";
                    "node.nick" = "Desktop Microphone";
                  };
                }
              ];
            };
          };

          /*
          WirePlumber's state-default-nodes hook remembers every sink that was ever manually
          selected in ~/.local/state/wireplumber/default-nodes and assigns historical entries
          priority 20001-i (> 15000), which causes find-best-default-node to bail out early
          and ignore priority.session whenever a new USB DAC or Bluetooth device connects.
          Keep audio.source / video.source restoration intact, but drive audio.sink by
          priority.session (Bluetooth > USB > Internal Speakers > HDMI), while still allowing
          in-session manual overrides until a higher-priority sink connects.
          */
          extraScripts."default-nodes/audio-sink-priority.lua" = ''
            local nutils = require ("node-utils")
            local futils = require ("filter-utils")
            local log = Log.open_topic ("s-default-nodes")

            local seen_sinks = {}

            local function isSmartFilter (node_props)
              local link_group = node_props ["node.link-group"]
              if link_group == nil then
                return false
              end
              local media_class = node_props ["media.class"] or ""
              local direction = media_class:find ("Source", 1, true) and "output" or "input"
              return futils.is_filter_smart (direction, link_group)
            end

            SimpleEventHook {
              name = "default-nodes/clear-stored-audio-sink-on-startup",
              after = "default-nodes/metadata-added",
              interests = {
                EventInterest {
                  Constraint { "event.type", "=", "metadata-added" },
                  Constraint { "metadata.name", "=", "default" },
                },
              },
              execute = function (event)
                local source = event:get_source ()
                local om = source:call ("get-object-manager", "metadata")
                local metadata = om:lookup { Constraint { "metadata.name", "=", "default" } }
                if metadata == nil then
                  return
                end
                if metadata:find (0, "default.configured.audio.sink") then
                  log:info ("clearing persisted default.configured.audio.sink on startup")
                  metadata:set (0, "default.configured.audio.sink", nil, nil)
                end
              end
            }:register ()

            SimpleEventHook {
              name = "default-nodes/enforce-audio-sink-priority",
              after = {
                "default-nodes/find-selected-default-node",
                "default-nodes/find-stored-default-node",
              },
              before = "default-nodes/find-best-default-node",
              interests = {
                EventInterest {
                  Constraint { "event.type", "=", "select-default-node" },
                },
              },
              execute = function (event)
                local props = event:get_properties ()
                if props ["default-node.type"] ~= "audio.sink" then
                  return
                end

                local available_nodes = event:get_data ("available-nodes")
                available_nodes = available_nodes and available_nodes:parse ()
                if not available_nodes then
                  return
                end

                local current_sinks = {}
                local smart_filters = {}
                for _, node_props in ipairs (available_nodes) do
                  local name = node_props ["node.name"]
                  if name then
                    if isSmartFilter (node_props) then
                      smart_filters [name] = true
                    else
                      current_sinks [name] = nutils.get_session_priority (node_props)
                    end
                  end
                end

                local selected_node = event:get_data ("selected-node")
                local selected_prio = event:get_data ("selected-node-priority") or 0
                local clear_selection = false
                local clear_configured_metadata = false

                if selected_node and smart_filters [selected_node] then
                  log:info ("rejecting smart filter as default audio.sink: " .. selected_node)
                  clear_selection = true
                  clear_configured_metadata = selected_prio >= 30000
                elseif selected_prio > 15000 and selected_prio < 30000 then
                  -- Historical entry from state-default-nodes; defer to priority.session.
                  clear_selection = true
                elseif selected_node and selected_prio >= 30000 then
                  local cur_prio = current_sinks [selected_node] or 0
                  for name, prio in pairs (current_sinks) do
                    if seen_sinks [name] == nil and prio > cur_prio then
                      log:info (string.format (
                        "higher-priority audio.sink connected (%s, prio=%d > %s, prio=%d); clearing manual override",
                        name, prio, selected_node, cur_prio
                      ))
                      clear_selection = true
                      clear_configured_metadata = true
                      break
                    end
                  end
                end

                seen_sinks = current_sinks

                if clear_configured_metadata then
                  local source = event:get_source ()
                  local om = source:call ("get-object-manager", "metadata")
                  local metadata = om:lookup { Constraint { "metadata.name", "=", "default" } }
                  if metadata ~= nil then
                    metadata:set (0, "default.configured.audio.sink", nil, nil)
                  end
                end

                if clear_selection then
                  event:set_data ("selected-node", nil)
                  event:set_data ("selected-node-priority", 0)
                end
              end
            }:register ()
          '';

          # Raw SPA-JSON instead of extraConfig: WirePlumber keeps quotes on JSON
          # strings in a component's `requires` array and fails to resolve them.
          configPackages = [
            (pkgs.writeTextDir "share/wireplumber/wireplumber.conf.d/55-audio-sink-priority.conf" ''
              wireplumber.components = [
                {
                  name = default-nodes/audio-sink-priority.lua, type = script/lua
                  provides = custom.audio-sink-priority
                  requires = [ metadata.default, metadata.filters ]
                }
              ]

              wireplumber.profiles = {
                main = {
                  custom.audio-sink-priority = required
                }
              }
            '')
          ];
        };
      };

      /*
      DBus
      */
      dbus = {
        enable = true;
        implementation = "broker";
        packages = with pkgs; [
          gcr_4
          gnome-settings-daemon
        ];
      };

      /*
      Misc
      */
      gnome.gnome-keyring.enable = true;
      gvfs.enable = true;
      udisks2.enable = true;

      /*
      DNS per network link, which NetworkManager feeds. Changing networks swaps
      the servers, and a VPN only gets the queries for its own domains (split
      DNS over D-Bus). With openresolv, NetBird takes /etc/resolv.conf over and
      keeps the nameservers of the network it was started on.
      */
      resolved.enable = mkDefault true;

      /*
      Hardware services, on real machines only (the aarch64 desktop is a VM)
      */

      # UEFI dbx, device and peripheral firmware via LVFS; limine signs
      # fwupd.efi with our sbctl keys
      fwupd.enable = isX86;

      # Authorises USB4/Thunderbolt devices (boltctl)
      hardware.bolt.enable = isX86;

      # SSD health, with a notification when SMART reports trouble
      smartd = mkIf isX86 {
        enable = true;
        extraOptions = ["-i" "3600"];
        notifications.systembus-notify.enable = true;
      };

      /*
      B-Tree FS: a throttled monthly scrub of the root file system
      */
      btrfs.autoScrub = {
        enable = mkDefault rootIsBtrfs;
        interval = mkDefault "monthly";
        limit = mkDefault "250M";
      };

      # Deliver earlyoom killHook (and smartd) system-bus notifications to all desktops
      systembus-notify.enable = true;

      earlyoom = {
        enable = true;
        enableNotifications = false;
        freeMemThreshold = 7;
        freeMemKillThreshold = 5;
        freeSwapThreshold = 10;
        freeSwapKillThreshold = 5;
        reportInterval = 3600;
        # Do NOT pass `-g` (kill process group): Hyprland and its exec_cmd-launched
        # apps share greetd's PGID, so `-g` turns any kill of a browser/Electron
        # child into a SIGTERM to the entire Hyprland session (bypassing --avoid).
        # `electron` is intentionally omitted from `--prefer`: Electron renderers
        # already self-boost oom_score_adj to 300, so adding earlyoom's +300 caused
        # tiny 50 MiB renderers to outscore multi-GiB runaways.
        extraArgs = [
          "--prefer"
          "(^|/)(nix|nix-build|cc1plus|cc1|ld|lld|rustc|cargo|node|vite|webpack|esbuild|java|python3|magick|convert|ffmpeg|chrome|\\.zen-beta-wrapp|zen-bin|zen|helium)$"
          "--avoid"
          "(^|/)(Hyprland|swaync|waybar|systemd|dbus-broker|pipewire|wireplumber|sshd|ghostty|tmux|hey-computer|systembus-notify)$"
        ];
        killHook = earlyoomKillHook;
      };

      udev = {
        extraRules = ''
          # Use none scheduler on NVMe drives instead of linux-zen's kyber default
          ACTION=="add|change", KERNEL=="nvme[0-9]n[0-9]", ATTR{queue/scheduler}="none"
        '';
        # Trigger per-user oneshot automount units on SD-tagged block devices
        # (built-in SD/MMC readers and SD-tagged USB card readers) with zero idle
        # processes. SYSTEMD_USER_WANTS is a soft dependency, so hosts that turn
        # off services.configured.sd-card-automount ignore it silently.
        packages = [
          (pkgs.writeTextDir "lib/udev/rules.d/99-sd-card-automount.rules" ''
            SUBSYSTEM!="block", GOTO="sd_automount_end"
            # Only react to new device insertion (or actual media insertion in a card
            # reader); ignore generic "change" uevents fired by udev's block watch rule
            # when unmounting or closing a writable block device.
            ACTION=="add", GOTO="sd_automount_check"
            ACTION=="change", ENV{DISK_MEDIA_CHANGE}=="1", GOTO="sd_automount_check"
            GOTO="sd_automount_end"

            LABEL="sd_automount_check"
            KERNEL=="mmcblk[0-9]*boot[0-9]*|mmcblk[0-9]*rpmb*", GOTO="sd_automount_end"

            # Ensure partitions inherit SD drive tags from their parent disk
            ENV{DEVTYPE}=="partition", ENV{ID_DRIVE_FLASH_SD}=="", IMPORT{parent}="ID_DRIVE_*"

            # Match SD-tagged block devices only
            ENV{ID_DRIVE_FLASH_SD}=="1", GOTO="sd_automount_match"
            ENV{ID_DRIVE_MEDIA_FLASH_SD}=="1", GOTO="sd_automount_match"
            ENV{ID_DRIVE_MEDIA_FLASH_SDHC}=="1", GOTO="sd_automount_match"
            ENV{ID_DRIVE_MEDIA_FLASH_SDXC}=="1", GOTO="sd_automount_match"
            ENV{ID_DRIVE_MEDIA_FLASH_SD_COMBO}=="1", GOTO="sd_automount_match"
            ENV{ID_DRIVE_MEDIA_FLASH_SDIO}=="1", GOTO="sd_automount_match"
            GOTO="sd_automount_end"

            LABEL="sd_automount_match"
            ENV{ID_FS_USAGE}=="filesystem", TAG+="systemd", ENV{SYSTEMD_USER_WANTS}+="sd-card-automount@%k.service", GOTO="sd_automount_end"
            ENV{DEVTYPE}=="disk", TAG+="systemd", ENV{SYSTEMD_USER_WANTS}+="sd-card-automount-disk@%k.service"

            LABEL="sd_automount_end"
          '')
        ];
      };
    };

    systemd = {
      coredump.settings.Coredump = {
        Storage = "external";
        Compress = "yes";
        MaxUse = "1G";
        ProcessSizeMax = "1G";
      };

      # Replaced by earlyoom, which reacts faster on Hyprland without per-app cgroup scopes
      oomd.enable = false;

      # Prevent boot-time Home Manager dconf activation from spawning gvfsd-fuse
      # on a throwaway dbus-run-session without XDG_RUNTIME_DIR, which segfaults
      # on bus teardown and leaves a stale ~/.gvfs FUSE mount (home-manager#10203).
      services."home-manager-${systemArgs.username}" = mkIf config.configured.home-manager.enable {
        environment.GIO_USE_VFS = "local";
      };
    };

    security = {
      polkit.enable = true;
      rtkit.enable = true;
    };

    boot = {
      # RAM-backed /tmp on desktops avoids stale Unix sockets across boots and
      # redundant tmpfiles cleanup warnings while leaving small servers on disk.
      tmp.useTmpfs = mkDefault true;
      # linux-zen is marked broken on aarch64
      kernelPackages =
        if isX86
        then pkgs.linuxPackages_zen
        else pkgs.linuxPackages_latest;
      binfmt.emulatedSystems =
        if isX86
        then ["aarch64-linux"]
        else ["x86_64-linux"];
      consoleLogLevel = 0;
      plymouth = {
        enable = true;
        theme = "soot-furnace";
        themePackages = [
          pkgs.soot-furnace-plymouth-theme
        ];
        # Plymouth 26 ignores simpledrm for DeviceTimeout (8s) by default,
        # leaving the screen black until late stage-2 GPU drivers load
        # (nixpkgs#526076). Render immediately on the UEFI GOP framebuffer
        # without putting amdgpu/nvidia in the initrd (which breaks
        # hibernation resume on worknix and bloats 512 MiB ESPs on desknix).
        extraConfig = ''
          UseSimpledrm=1
        '';
      };
      kernelParams = [
        "quiet"
        "rd.systemd.show_status=false"
        "rd.udev.log_level=3"
        "udev.log_priority=3"
      ];
      kernelModules = ["tcp_bbr"];
      kernel.sysctl = {
        # TCP BBR congestion control with fq pacing
        "net.core.default_qdisc" = "fq";
        "net.ipv4.tcp_congestion_control" = "bbr";

        /*
        Cap unwritten (dirty) page cache in bytes instead of the default 10%/20%
        of RAM, which is 1.6/3.2 GiB at 16 GiB and twice that at 32 GiB. A large
        dirty cache makes copies to slow disks or USB sticks look done while
        gigabytes are still pending, then stalls every writer while it flushes.
        256 MiB is a fraction of a second for an SSD
        */
        "vm.dirty_background_bytes" = 67108864; # 64 MiB
        "vm.dirty_bytes" = 268435456; # 256 MiB
      };
      extraModprobeConfig = ''
        # German regulatory domain for Wi-Fi; in the world domain 6 GHz stays off
        options cfg80211 ieee80211_regdom=DE
      '';
    };

    networking = {
      firewall = {
        allowedUDPPortRanges = [
          {
            # Apple AirPlay
            from = 6001;
            to = 6002;
          }
        ];
      };
    };

    hardware = lib.mkIf isX86 {
      # DDC/CI (/dev/i2c-*) for external monitor brightness control
      i2c.enable = true;
      wirelessRegulatoryDatabase = true;
      bluetooth = lib.mkIf config.configured.host.hasBluetooth {
        enable = true;
        powerOnBoot = true;
        settings = {
          General = {
            Name = systemArgs.hostname;
            ControllerMode = "dual";
            FastConnectable = "false";
            Experimental = "true";
            # Enable Bluetooth ISO sockets so BlueZ's BAP plugin (LE Audio / LC3) can probe
            KernelExperimental = "6fbaf188-05e0-496a-9885-d6ddfdb4e03e";
          };
          Policy = {AutoEnable = "true";};
          LE = {EnableAdvMonInterleaveScan = 1;};
        };
      };
      # Bluetooth Xbox One / Series X|S controller driver (handles ERTM quirk);
      # keyed on configured.host.hasBluetooth because NixOS's xpadneo module itself
      # defines hardware.bluetooth.enable, so referencing bluetooth.enable directly recurses.
      xpadneo.enable = lib.mkDefault config.configured.host.hasBluetooth;
    };

    virtualisation = lib.mkIf isX86 {
      spiceUSBRedirection.enable = true;
      libvirtd = {
        enable = true;
        # lets libvirt find virtiofsd for <filesystem type='mount'> host shares
        qemu.vhostUserPackages = [pkgs.virtiofsd];
      };
    };

    programs = {
      seahorse.enable = true;
      virt-manager.enable = isX86;
      dconf.enable = true;
      steam = lib.mkIf isX86 {
        enable = true;
        extraPackages = [pkgs.mangohud];
        package = pkgs.steam.override {
          extraEnv = lib.optionalAttrs isDev {
            MANGOHUD = "1";
          };
        };
        remotePlay.openFirewall = true;
        dedicatedServer.openFirewall = true;
        localNetworkGameTransfers.openFirewall = true;
      };
      gamescope = {
        enable = isX86;
        capSysNice = true;
      };
      gamemode.enable = isX86;
      kdeconnect.enable = true;
      _1password.enable = mkDefault true;
      _1password-gui = {
        enable = mkDefault true;
        polkitPolicyOwners = [systemArgs.username];
      };
    };

    environment = {
      pathsToLink = ["/share/xdg-desktop-portal" "/share/applications"];
      etc = {
        "strongswan.conf" = {
          enable = true;
          user = "root";
          group = "root";
          mode = "0644";
          text = "";
        };
        # Allow the 1Password desktop app to pair with Nix-wrapped Zen and Helium
        "1password/custom_allowed_browsers" = mkIf config.programs._1password-gui.enable {
          mode = "0755";
          text = ''
            zen
            zen-bin
            zen-beta
            .zen-beta-wrapped
            helium
          '';
        };
      };
      systemPackages = with pkgs; [
        bibata-cursors
        (runCommandLocal "bibata-cursor-default-theme" {} ''
          mkdir -p $out/share/icons
          ln -s ${bibata-cursors}/share/icons/Bibata-Modern-Ice $out/share/icons/default
        '')
        qemu
        quickemu
      ];
    };
  };
}
