/*
One-click false-positive recovery for npu-dictate "Hey Puter" wake word detection
(launched from the search via the "Finetune Wake Word Model after false positive"
XDG desktop entry).

Automatically ingests all unconsumed dropped/cancelled trigger clips from
$XDG_RUNTIME_DIR/npu-dictate/recent-triggers/ into enroll/negatives/ (never
touching real "asked" turns, or asking which clip it was in a window of our shell
when only "asked"/"followup" clips exist), warm-finetunes the hey_puter
HybridWakeHead without overwriting voiceprint.json, reloads the live daemon,
re-encrypts secrets/npu-dictate-hey-puter.onnx.age via agenix, and commits it.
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
  # wakeword-pick-clip CLIP…: which one was the false alarm? Prints its number,
  # from 0. Exits with 1 if none was chosen, and with 2 if no window could open
  wakeword-pick-clip = helpers.mkScript {
    name = "wakeword-pick-clip";
    runtimeInputs = [pkgs.coreutils pkgs.jq];
    text = ''
      rows=""
      number=0
      for wav in "$@"; do
        stem="$(basename "$wav" .wav)"
        # Without readable JSON next to the clip its name has to do
        row="$(jq -c --arg id "$number" --arg stem "$stem" '
          def line: gsub("[[:cntrl:]]+"; " ");
          {row: {
            id: $id,
            title: (.transcript // "(no transcript)" | line | if . == "" then $stem else . end),
            subtitle: ([
              (if .ts_ms then .ts_ms / 1000 | floor | strflocaltime("%H:%M:%S") else empty end),
              (.outcome // "unknown"),
              "\(.head // "wake") \(if .wake_score then .wake_score * 100 | round / 100 else "?" end)"
            ] | join(" · ") | line),
            icon: {name: "voice"}
          }}
        ' "''${wav%.wav}.json" 2>/dev/null || true)"
        [ -n "$row" ] ||
          row="$(jq -cn --arg id "$number" --arg stem "$stem" '{row: {id: $id, title: $stem, icon: {name: "voice"}}}')"
        rows+="$row"$'\n'
        number=$((number + 1))
      done
      printf '%s' "$rows" |
        ${lib.optionalString wakeEnabled "${hmCfg.programs.wayland-shell.package}/bin/"}wayland-shell pick --placeholder "Which one was a false alarm?" --icon voice
    '';
  };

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
            -n nix-mascot-with-microphone \
            -h string:synchronous:wakeword-finetune \
            --urgency=low \
            --expire-time=0 \
            "Wake Word Finetune" \
            "Training…
        $1" || true
        }

        notify_done() {
          ${scripts.nixos-notify} \
            -n nix-mascot-celebrating \
            -h string:synchronous:wakeword-finetune \
            --urgency=normal \
            --expire-time=8000 \
            "Wake Word Model Updated" \
            "$1" || true
          ${helpers.playSound "clipboard"}
        }

        notify_error() {
          ${scripts.nixos-notify} \
            -n nix-mascot-panicked \
            -h string:synchronous:wakeword-finetune \
            --urgency=critical \
            --expire-time=10000 \
            "Wake Word Finetune Failed" \
            "$1" || true
        }

        exec 9>"$lock_file"
        if ! flock -n 9; then
          notify_error "Another wake word fine-tune is already running."
          exit 1
        fi

        pos_count=0
        if [ -d "$enroll_dir/hey_puter" ]; then
          for f in "$enroll_dir/hey_puter"/*.wav; do
            [ -e "$f" ] || continue
            pos_count=$((pos_count + 1))
          done
        fi
        if [ "$pos_count" -lt 10 ]; then
          notify_error "Only $pos_count local clips for hey_puter on ${systemArgs.hostname}. Run on your primary training host (or sync enroll/ first)."
          exit 1
        fi

        auto_fps=()
        ambiguous_clips=()
        if [ -d "$recent_dir" ]; then
          for f in "$recent_dir"/*.wav; do
            [ -e "$f" ] || continue
            stem="$(basename "$f" .wav)"
            meta_json="$recent_dir/$stem.json"
            outcome="dropped"
            if [ -f "$meta_json" ]; then
              outcome="$(jq -r '.outcome // "dropped"' "$meta_json" 2>/dev/null || printf 'dropped')"
            fi
            case "$outcome" in
              dropped|cancelled|followup_dropped)
                auto_fps+=("$f")
                ;;
              *)
                ambiguous_clips+=("$f")
                ;;
            esac
          done
        fi

        selected_fps=()
        if [ "''${#auto_fps[@]}" -gt 0 ]; then
          selected_fps=("''${auto_fps[@]}")
        elif [ "''${#ambiguous_clips[@]}" -gt 0 ]; then
          # The newest first
          newest=()
          for (( idx = ''${#ambiguous_clips[@]} - 1; idx >= 0; idx-- )); do
            newest+=("''${ambiguous_clips[$idx]}")
          done
          rc=0
          choice="$(${scripts.wakeword-pick-clip} "''${newest[@]}")" || rc=$?
          # 1 is Esc
          [ "$rc" -ne 1 ] || exit 0
          if ! [[ "$rc" -eq 0 && "$choice" =~ ^[0-9]+$ ]]; then
            notify_error "Could not open the menu"
            exit 1
          fi
          selected_fps=("''${newest[$choice]}")
        else
          notify_error "No recent wake word trigger clip found in $recent_dir."
          exit 1
        fi

        mkdir -p "$neg_dir"
        chmod 700 "$neg_dir"
        ingested=0
        last_label=""
        for wav in "''${selected_fps[@]}"; do
          stem="$(basename "$wav" .wav)"
          meta_json="$recent_dir/$stem.json"
          clip_label="$stem"
          if [ -f "$meta_json" ]; then
            head_name="$(jq -r '.head // "hey_puter"' "$meta_json" 2>/dev/null || printf 'hey_puter')"
            wake_score="$(jq -r 'if .wake_score then ((.wake_score * 100 | round) / 100 | tostring) else "" end' "$meta_json" 2>/dev/null || true)"
            clip_label="$head_name''${wake_score:+ ($wake_score)}"
          fi
          dest_wav="$neg_dir/fp_''${stem}.wav"
          install -m 0600 "$wav" "$dest_wav"
          rm -f "$wav" "$meta_json"
          ingested=$((ingested + 1))
          last_label="$clip_label"
        done

        notify_progress "Added $ingested false-positive clip(s) ($last_label) to negatives"

        log_file="$(mktemp "$runtime_dir/wakeword-finetune-XXXXXX.log")"
        trap 'rm -f "$log_file"' EXIT

        set +e
        PYTHONUNBUFFERED=1 ${npuDictate} wake enroll --finetune-only --heads-only --mode auto 2>&1 | tee "$log_file" | while IFS= read -r line; do
          case "$line" in
            Loaded*user-neg\ windows*)
              notify_progress "Extracted negative features…"
              ;;
            *\[hey_puter\]*)
              notify_progress "Training hey_puter HybridWakeHead…"
              ;;
            *Trained\ hey_puter.onnx*)
              notify_progress "Finished hey_puter; reloading daemon…"
              ;;
            Daemon\ reload\ response:*)
              notify_progress "Daemon reloaded; encrypting model…"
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

        notify_progress "Encrypting hey_puter model into NixConfig…"
        if ! ${scripts.publish-wakeword-secrets} --models >>"$log_file" 2>&1; then
          err_tail="$(tail -n 3 "$log_file" | tr '\n' ' ')"
          notify_error "Failed to encrypt model: $err_tail"
          exit 1
        fi

        notify_progress "Committing updated model to NixConfig…"
        git -C "$flake_path" add -- secrets/npu-dictate-hey-puter.onnx.age >>"$log_file" 2>&1 || true
        if ! git -C "$flake_path" commit --only \
          -m "npu-dictate: update hey_puter wakeword model after false positive" \
          -- secrets/npu-dictate-hey-puter.onnx.age >>"$log_file" 2>&1; then
          err_tail="$(tail -n 3 "$log_file" | tr '\n' ' ')"
          notify_error "Model trained & encrypted, but git commit failed: $err_tail"
          exit 1
        fi

        summary="Committed updated hey_puter model to NixConfig (+$ingested FP)."
        cal_file="$data_dir/models/calibration.json"
        if [ -f "$cal_file" ]; then
          metrics="$(jq -r '
            def pct(x): ((x * 100 | round) | tostring) + "%";
            .heads.hey_puter as $h |
            if $h then "hey_puter: \(pct($h.user_pos_recall_072 // 0)) val (thr=\($h.recommended_threshold // "?")), neg_max=\($h.user_neg_max_peak // 0)" else "" end
          ' "$cal_file" 2>/dev/null || true)"
          if [ -n "$metrics" ]; then
            summary="$metrics (+$ingested FP) — committed to NixConfig."
          fi
        fi

        notify_done "$summary"
      '';
  };
}
