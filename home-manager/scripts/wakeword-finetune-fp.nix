/*
One-click false-positive recovery for npu-dictate wakeword detection
(launched from Rofi drun via the "Finetune Wakeword Model after false-positive"
XDG desktop entry).

Promotes the latest ephemeral trigger clip from
$XDG_RUNTIME_DIR/npu-dictate/recent-triggers/ into enroll/negatives/, retrains
both wakeword heads in scratch mode while updating a transient SwayNC progress
notification, re-encrypts the updated ONNX heads into NixConfig via agenix,
commits them, and pings on completion.
*/
{
  pkgs,
  lib,
  config,
  systemArgs,
  scripts,
  helpers,
  host,
  ...
}: let
  hmCfg = config.home-manager.users.${systemArgs.username} or {};
  wakeEnabled = (!host.isDarwin) && (hmCfg.programs.configured.npu-dictate.wake.enable or false);
  npuDictate = lib.optionalString wakeEnabled (lib.getExe hmCfg.programs.npu-dictate.package);
in {
  wakeword-finetune-fp = helpers.mkScript {
    name = "wakeword-finetune-fp";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.git
      pkgs.jq
      pkgs.util-linux
    ];
    text =
      if !wakeEnabled
      then ''
        echo "wakeword-finetune-fp: npu-dictate wakeword is not enabled on this host" >&2
        exit 1
      ''
      else ''
        runtime_dir="''${XDG_RUNTIME_DIR:-/tmp}"
        recent_dir="$runtime_dir/npu-dictate/recent-triggers"
        data_dir="''${XDG_DATA_HOME:-$HOME/.local/share}/npu-dictate"
        enroll_dir="$data_dir/enroll"
        neg_dir="$enroll_dir/negatives"
        flake_path="${host.flakePath}"
        lock_file="$runtime_dir/wakeword-finetune.lock"

        notify_progress() {
          ${scripts.nixos-notify} -e \
            --app-name=npu-dictate \
            -i ${../../assets/nix-flake/thinking.png} \
            -h string:synchronous:wakeword-finetune \
            --urgency=low \
            --expire-time=0 \
            "Wakeword Finetune" \
            "Training...
        $1" || true
        }

        notify_done() {
          ${scripts.nixos-notify} \
            --app-name=npu-dictate \
            -i ${../../assets/nix-flake/thinking.png} \
            -h string:synchronous:wakeword-finetune \
            --urgency=normal \
            --expire-time=8000 \
            "Wakeword Model Updated" \
            "$1" || true
          ${helpers.playSound "clipboard"}
        }

        notify_error() {
          ${scripts.nixos-notify} \
            --app-name=npu-dictate \
            -i ${../../assets/nix-flake/panicked.png} \
            -h string:synchronous:wakeword-finetune \
            --urgency=critical \
            --expire-time=10000 \
            "Wakeword Finetune Failed" \
            "$1" || true
        }

        exec 9>"$lock_file"
        if ! flock -n 9; then
          notify_error "Another wakeword fine-tune is already running."
          exit 1
        fi

        latest_wav=""
        if [ -d "$recent_dir" ]; then
          for f in "$recent_dir"/*.wav; do
            [ -e "$f" ] || continue
            latest_wav="$f"
          done
        fi

        if [ -z "$latest_wav" ]; then
          notify_error "No recent wakeword trigger clip found in $recent_dir."
          exit 1
        fi

        for head in hey_computer hey_puter; do
          count=0
          if [ -d "$enroll_dir/$head" ]; then
            for f in "$enroll_dir/$head"/*.wav; do
              [ -e "$f" ] || continue
              count=$((count + 1))
            done
          fi
          if [ "$count" -lt 10 ]; then
            notify_error "Only $count local clips for $head on ${systemArgs.hostname}. Run on your primary training host (or sync enroll/ first)."
            exit 1
          fi
        done

        stem="$(basename "$latest_wav" .wav)"
        meta_json="$recent_dir/$stem.json"
        clip_label="$stem"
        if [ -f "$meta_json" ]; then
          head_name="$(jq -r '.head // "wake"' "$meta_json" 2>/dev/null || printf 'wake')"
          wake_score="$(jq -r 'if .wake_score then ((.wake_score * 100 | round) / 100 | tostring) else "" end' "$meta_json" 2>/dev/null || true)"
          clip_label="$head_name''${wake_score:+ ($wake_score)}"
        fi

        mkdir -p "$neg_dir"
        chmod 700 "$neg_dir"
        dest_wav="$neg_dir/fp_''${stem}.wav"
        install -m 0600 "$latest_wav" "$dest_wav"
        rm -f "$latest_wav" "$meta_json"

        notify_progress "Added false positive ($clip_label) to negatives"

        log_file="$(mktemp "$runtime_dir/wakeword-finetune-XXXXXX.log")"
        trap 'rm -f "$log_file"' EXIT

        set +e
        PYTHONUNBUFFERED=1 ${npuDictate} wake enroll --finetune-only --mode scratch 2>&1 | tee "$log_file" | while IFS= read -r line; do
          case "$line" in
            Loaded*user-neg\ windows*)
              notify_progress "Extracted negative features..."
              ;;
            *\[hey_computer\]*)
              notify_progress "Training hey_computer..."
              ;;
            *Trained\ hey_computer.onnx*)
              notify_progress "Finished hey_computer; preparing hey_puter..."
              ;;
            *\[hey_puter\]*)
              notify_progress "Training hey_puter..."
              ;;
            *Trained\ hey_puter.onnx*)
              notify_progress "Finished hey_puter; reloading daemon..."
              ;;
            Daemon\ reload\ response:*)
              notify_progress "Daemon reloaded; encrypting models..."
              ;;
          esac
        done
        train_rc="''${PIPESTATUS[0]}"
        set -e

        if [ "$train_rc" -ne 0 ]; then
          err_tail="$(tail -n 3 "$log_file" | tr '\n' ' ')"
          notify_error "Training failed (exit $train_rc): $err_tail"
          exit "$train_rc"
        fi

        notify_progress "Encrypting models into NixConfig..."
        if ! ${scripts.publish-wakeword-secrets} --models >>"$log_file" 2>&1; then
          err_tail="$(tail -n 3 "$log_file" | tr '\n' ' ')"
          notify_error "Failed to encrypt models: $err_tail"
          exit 1
        fi

        notify_progress "Committing updated models to NixConfig..."
        if ! git -C "$flake_path" commit --only \
          -- secrets/npu-dictate-hey-computer.onnx.age secrets/npu-dictate-hey-puter.onnx.age \
          -m "npu-dictate: update wakeword models after false positive" >>"$log_file" 2>&1; then
          err_tail="$(tail -n 3 "$log_file" | tr '\n' ' ')"
          notify_error "Models trained & encrypted, but git commit failed: $err_tail"
          exit 1
        fi

        summary="Committed updated models to NixConfig."
        cal_file="$data_dir/models/calibration.json"
        if [ -f "$cal_file" ]; then
          metrics="$(jq -r '
            def pct(x): ((x * 100 | round) | tostring) + "%";
            .heads | to_entries | map("\(.key): \(pct(.value.user_pos_recall_072 // 0)) val, neg_max=\(.value.user_neg_max_peak // 0)") | join(" · ")
          ' "$cal_file" 2>/dev/null || true)"
          if [ -n "$metrics" ]; then
            summary="$metrics — committed to NixConfig."
          fi
        fi

        notify_done "$summary"
      '';
  };
}
