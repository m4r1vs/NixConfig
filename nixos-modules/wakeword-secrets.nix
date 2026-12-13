{
  config,
  lib,
  pkgs,
  systemArgs,
  ...
}:
with lib; let
  cfg = config.configured.wakewordSecrets;
  voiceprintFile = ../secrets/npu-dictate-voiceprint-${systemArgs.hostname}.age;
  userSecret = file: {
    inherit file;
    owner = systemArgs.username;
    group = "users";
    mode = "0400";
  };
in {
  options.configured.wakewordSecrets = {
    enable = mkEnableOption "agenix-encrypted personal wakeword model (hey_puter) and per-host speaker voiceprint for npu-dictate";
  };

  config = mkIf cfg.enable {
    age.secrets =
      {
        npu-dictate-hey-puter = userSecret ../secrets/npu-dictate-hey-puter.onnx.age;
      }
      // optionalAttrs (builtins.pathExists voiceprintFile) {
        npu-dictate-voiceprint = userSecret voiceprintFile;
      };

    # Ensure WebRTC AEC reference monitor (`hey_computer_aec.sink`) taps the
    # post-EQ / post-limiter hardware Audio/Sink when a WirePlumber smart filter
    # (e.g. `worknix-speaker-eq`) wraps the active output sink, while still
    # dynamically following `@DEFAULT_SINK@` across USB DAC / HDMI / speakers.
    services.pipewire.wireplumber = mkIf config.services.pipewire.enable {
      extraScripts."linking/hey-computer-aec-post-filter.lua" = ''
        local lutils = require ("linking-utils")
        local cutils = require ("common-utils")
        local futils = require ("filter-utils")
        local log = Log.open_topic ("s-linking")

        SimpleEventHook {
          name = "linking/hey-computer-aec-post-filter",
          after = { "linking/get-filter-from-target" },
          before = "linking/prepare-link",
          interests = {
            EventInterest {
              Constraint { "event.type", "=", "select-target" },
            },
          },
          execute = function (event)
            local source, om, si, si_props, si_flags, target =
                lutils:unwrap_select_target_event (event)
            if target == nil or si == nil then
              return
            end

            local node = si:get_associated_proxy ("node")
            if node == nil or node.properties == nil then
              return
            end
            if node.properties ["node.name"] ~= "hey_computer_aec.sink" then
              return
            end

            local target_direction = cutils.getTargetDirection (si.properties)
            local unwrapped = target
            for _ = 1, 8 do
              local t_node = unwrapped:get_associated_proxy ("node")
              if t_node == nil or t_node.properties == nil then
                break
              end
              local lg = t_node.properties ["node.link-group"]
              if lg == nil or not futils.is_filter_smart (target_direction, lg) then
                break
              end
              local next_target = futils.get_filter_target (target_direction, lg)
              if next_target == nil then
                break
              end
              unwrapped = next_target
            end

            if unwrapped ~= target then
              local passthrough_compatible, can_passthrough =
                  lutils.checkPassthroughCompatibility (si, unwrapped)
              if lutils.canLink (si_props, unwrapped) and passthrough_compatible then
                log:info (si, string.format (
                  "hey_computer_aec.sink unwrapped smart filter -> post-DSP sink %s (%s)",
                  tostring (unwrapped.properties ["node.name"]),
                  tostring (unwrapped.properties ["node.id"])
                ))
                si_flags.can_passthrough = can_passthrough
                event:set_data ("target", unwrapped)
              end
            end
          end
        }:register ()
      '';

      configPackages = [
        (pkgs.writeTextDir "share/wireplumber/wireplumber.conf.d/53-hey-computer-aec-post-filter.conf" ''
          wireplumber.components = [
            {
              name = linking/hey-computer-aec-post-filter.lua, type = script/lua
              provides = custom.hey-computer-aec-post-filter
              requires = [ metadata.filters ]
            }
          ]

          wireplumber.profiles = {
            main = {
              custom.hey-computer-aec-post-filter = required
            }
          }
        '')
      ];
    };
  };
}
