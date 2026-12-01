{
  lib,
  config,
  pkgs,
  ...
}:
with lib; let
  cfg = config.services.configured.spotlight;
  /*
  Syncs the Exclusions array of a Spotlight VolumeConfiguration.plist (the list
  behind System Settings > Spotlight > Search Privacy). Only entries this script
  added before (recorded in the state file) are removed again, so folders added
  by hand in System Settings stay. Paths that do not exist yet are skipped and
  get added on a later activation.
  Usage: spotlight-exclusions <plist> <state-file> <path>...
  */
  syncExclusions = pkgs.writeShellScript "spotlight-exclusions" ''
    set -euo pipefail
    export PATH=${makeBinPath [pkgs.jq pkgs.coreutils]}:/usr/bin:/bin
    plist="$1"
    state="$2"
    shift 2
    buddy=/usr/libexec/PlistBuddy

    if [ ! -f "$plist" ]; then
      echo "spotlight: $plist not found, skipping exclusions" >&2
      exit 0
    fi

    mapfile -t current < <(plutil -extract Exclusions json -o - "$plist" 2>/dev/null | jq -r '.[]' || true)
    managed=()
    [ -f "$state" ] && mapfile -t managed < "$state"

    wanted=()
    for d in "$@"; do [ -e "$d" ] && wanted+=("$d"); done

    # Keep what was not ours, then add everything wanted (in order, no duplicates)
    desired=()
    for c in "''${current[@]}"; do
      ours=
      for m in "''${managed[@]}"; do [ "$c" = "$m" ] && ours=1 && break; done
      [ -z "$ours" ] && desired+=("$c")
    done
    for w in "''${wanted[@]}"; do
      dup=
      for x in "''${desired[@]}"; do [ "$x" = "$w" ] && dup=1 && break; done
      [ -z "$dup" ] && desired+=("$w")
    done

    printf '%s\n' "''${wanted[@]}" > "$state"

    if [ "$(printf '%s\n' "''${current[@]}")" = "$(printf '%s\n' "''${desired[@]}")" ]; then
      exit 0
    fi

    $buddy -c 'Delete :Exclusions' "$plist" 2>/dev/null || true
    $buddy -c 'Add :Exclusions array' "$plist"
    for d in "''${desired[@]}"; do
      $buddy -c "Add :Exclusions: string $d" "$plist"
    done
    echo "spotlight: ''${#desired[@]} folders excluded from indexing"
    # mds reads the list on start; launchd restarts it right away
    killall mds 2>/dev/null || true
  '';
in {
  options.services.configured.spotlight = {
    enable = mkEnableOption "Manage folders excluded from Spotlight indexing";
    exclusions = mkOption {
      type = with types; listOf str;
      default = [];
      description = "Absolute paths Spotlight must not index (System Settings > Spotlight > Search Privacy).";
    };
  };

  config = mkIf cfg.enable {
    system.activationScripts.postActivation.text = mkAfter ''
      echo "setting up Spotlight exclusions..." >&2
      ${syncExclusions} /System/Volumes/Data/.Spotlight-V100/VolumeConfiguration.plist \
        /var/db/nix-darwin-spotlight-exclusions \
        ${escapeShellArgs cfg.exclusions} || echo "spotlight: failed to update exclusions" >&2
    '';
  };
}
