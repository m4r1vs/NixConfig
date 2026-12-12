{
  helpers,
  scripts,
  ...
}: {
  toggle-hdr-reference-mode = helpers.mkScript {
    name = "toggle-hdr-reference-mode";
    text =
      # bash
      ''
        default_preset="Apple XDR Display (P3-1600 nits)"
        hdr_preset="HDR Video (P3-ST 2084)"

        if ! result=$(/usr/bin/osascript -l JavaScript - "$default_preset" "$hdr_preset" 2>&1 <<'JXA'
        function run(argv) {
          var defaultName = argv[0];
          var hdrName = argv[1];

          ObjC.import("Foundation");
          var bundle = $.NSBundle.bundleWithPath("/System/Library/PrivateFrameworks/MonitorPanel.framework");
          if (!bundle || !bundle.load) {
            throw new Error("Could not load MonitorPanel.framework");
          }

          var mgr = $.NSClassFromString("MPDisplayMgr").alloc.init;
          var displays = mgr.displays;
          var builtin = null;
          for (var i = 0; i < displays.count; i++) {
            var d = displays.objectAtIndex(i);
            if (d.isBuiltIn && d.hasPresets) {
              builtin = d;
              break;
            }
          }
          if (!builtin) {
            throw new Error("Built-in XDR display not available");
          }

          var activeName = builtin.activePreset ? ObjC.unwrap(builtin.activePreset.presetName) : "";
          var targetName = (activeName === hdrName) ? defaultName : hdrName;

          var presets = builtin.presets;
          var target = null;
          for (var j = 0; j < presets.count; j++) {
            var p = presets.objectAtIndex(j);
            if (p.isValid && ObjC.unwrap(p.presetName) === targetName) {
              target = p;
              break;
            }
          }
          if (!target) {
            throw new Error("Preset not found: " + targetName);
          }

          if (!builtin.setActivePreset(target)) {
            throw new Error("Failed to switch preset to: " + targetName);
          }

          return targetName;
        }
        JXA
        ); then
          ${scripts.nixos-notify} -u normal -i ${../../assets/nix-flake/panicked.png} -e -t 5000 -h string:synchronous:toggle-hdr-reference-mode \
            "Failed to Toggle Reference Mode" "$result"
          exit 1
        fi

        if [ "$result" = "$hdr_preset" ]; then
          ${scripts.nixos-notify} -u low -i ${../../assets/nix-flake/with-monitor.png} -e -t 4000 -h string:synchronous:toggle-hdr-reference-mode \
            "HDR Reference Mode" "$result"
        else
          ${scripts.nixos-notify} -u low -i ${../../assets/nix-flake/with-monitor.png} -e -t 4000 -h string:synchronous:toggle-hdr-reference-mode \
            "Default XDR Mode" "$result"
        fi
      '';
  };
}
