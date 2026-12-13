# Wakeword Detection & Fine-Tuning (`npu-dictate`)

Always-on wakeword detection (`Hey 'Puter`) runs inside `npu-dictate` and dispatches verified voice commands to `hey-computer` (push-to-talk `SUPER + v` continues accepting both `"Hey Puter, …"` and `"Hey Computer, …"`).

## Architecture

1. **Audio capture + PipeWire WebRTC AEC (`home-manager/modules/npu-dictate.nix` & `nixos-modules/wakeword-secrets.nix`):**
   - `60-echo-cancel.conf` creates `hey_computer_aec.source` with `noise_suppression=0` (preserving soft `/h/` and `/p/` wakeword onsets) while tracking `@DEFAULT_SINK@` dynamically across speakers, USB DACs, and HDMI.
   - `53-hey-computer-aec-post-filter.conf` unwraps WirePlumber smart filters (e.g. `worknix-speaker-eq`) so `hey_computer_aec.sink` always taps the **post-EQ, post-limiter** hardware sink monitor.
2. **Stage-1 `HybridWakeHead` (`hey_puter`, ~7.2k trainable params, ~101 KB ONNX):**
   - Combines per-channel background whitening `(x - μ) / σ`, a shift-tolerant 3-segment Temporal Conv1D classifier (`Hey -> Pu -> ter`), and a frozen closed-set farthest-point trajectory prototype gate (`K = 16` real multi-mic prototypes) trained **purely on your real recordings (zero TTS positive weights)**.
   - Preserves complete two-word phrases across voiceless `/p/` stop closures (`extract_full_wake_phrase`) and splices zero-gap co-articulated continuations during training.
   - Outputs a self-describing `[1, 6]` tensor embedding `recommended_threshold` and bit-exact `trained_at_unix` inside `hey_puter.onnx` itself.
3. **240 ms Silent Stage-1.5 Pre-Overlay Verification + Dual Per-Host Speaker Verification (`WeSpeaker CAM++`):**
   - When Stage-1 crosses threshold, `npu-dictate` begins buffering command audio and streaming Nemotron captions immediately while keeping the Wayland overlay hidden for **240 ms (3 × 80 ms chunks)**.
   - At `t + 240 ms`, it verifies the centered `1.21 s` wakeword audio slice against a **dual per-host `voiceprint.json`** (65% text-dependent `"Hey Puter"` takes recorded on that host's mic + 35% general voiceprint sentences), checks dual-branch `[disc_prob, proto_sim]` envelope bounds, and guards against uninterrupted background media monologues before showing the `Listening…` pill.
4. **Post-Wakeword Command Slicing & Two-Beat Pause Grace:**
   - Because `flm-serve` Whisper's English beam search otherwise fuses non-dictionary `"Hey Puter"` into adjacent command syllables (e.g. `"helps you at overtime"`), `npu-dictate` slices `command_buf` right after `"Hey Puter"` (`t_trigger - 420 ms` + `200 ms` digital-zero lead-in) while preserving the full `2.50 s` pre-roll in `archive_buf`, and strips any residual boundary syllables (`"Pura,"`, `"Peter,"`, `"Hey Pura,"`).
   - Supports both zero-pause fluent commands (`"Hey Puter, what time is it?"`) and unhurried two-beat pauses (`"Hey Puter … [up to 3.5 s] … what time is it?"`), plus conversational `FollowUp` turns verified against your host voiceprint (`speaker_threshold - 0.02`) while reserving `barge_in_speaker_threshold` strictly for interrupting active TTS playback.
5. **Declarative Encrypted Storage (`nixos-modules/wakeword-secrets.nix`):**
   - `secrets/npu-dictate-hey-puter.onnx.age` — shared across all personal wakeword hosts (`wakewordKeys` in `secrets/secrets.nix`), carrying its calibrated threshold and `trained_at_unix` inside the ONNX graph.
   - `secrets/npu-dictate-voiceprint-<hostname>.age` — encrypted per host (with `trained_at_unix` + host-specific `wake_embeddings`).
   - **Timestamp precedence:** `npu-dictate` compares embedded `trained_at_unix` rather than `/run/agenix` `tmpfs` boot-time `mtime`, so rebooting before `rebuild` never rolls back a newer locally-trained model.

## Handling a False Positive (One-Click)

`npu-dictate` archives the last 12 trigger clips (with full **2.50 s** pre-roll context, including dismissed/cancelled overlays) in `$XDG_RUNTIME_DIR/npu-dictate/recent-triggers/` (`0600`, wiped on reboot).

1. Open Rofi (`SUPER + Space`) and run **"Finetune Wakeword Model after false-positive"**.
2. `wakeword-finetune-fp` automatically:
   - Moves all unconsumed `dropped` / `cancelled` / `followup_dropped` clips into `~/.local/share/npu-dictate/enroll/negatives/fp_<ts>_<head>.wav` (never auto-ingesting real `"asked"` turns; if only `"asked"` / `"followup"` clips exist, opens a Rofi picker so you explicitly select the false-positive clip).
   - Warm-finetunes `hey_puter.onnx` via `npu-dictate wake enroll --finetune-only --heads-only --mode auto` (~6–10 s, leaving `voiceprint.json` untouched) and reloads the running daemon.
   - Re-encrypts `secrets/npu-dictate-hey-puter.onnx.age` via `publish-wakeword-secrets --models` and commits it cleanly to `NixConfig`.
3. Push `NixConfig` (`git push origin main`) when ready so other hosts receive the updated model on their next `rebuild`.

## Further Fine-Tuning & Improving Recall

### Recording more positive takes (varied rooms, distances, or cadences)

```sh
npu-dictate wake record hey_puter --takes 10 --no-train
npu-dictate wake enroll --finetune-only --mode auto
publish-wakeword-secrets
```

### Recording more hard negatives (media / spoken confusers)

```sh
npu-dictate wake collect-negatives --seconds 120
npu-dictate wake record negatives --takes 7
```

### Merging recordings from a second host (`desknix`)

1. Record on the other host into a staging directory with `--no-train`:
   ```sh
   npu-dictate wake record hey_puter --takes 15 --no-train --recordings-dir ~/desknix-enroll
   npu-dictate wake record negatives --takes 7 --no-train --recordings-dir ~/desknix-enroll
   ```
2. Copy into `worknix`'s `~/.local/share/npu-dictate/enroll/` with a `desknix_` prefix (`enroll.rs` automatically excludes `<otherhost>_take_*.wav` from `worknix`'s per-host `voiceprint.json` while `finetune_user.py` includes them in the shared `hey_puter.onnx` prototypes):
   ```sh
   for sub in hey_puter negatives; do
     for f in $(ssh desknix "ls ~/desknix-enroll/$sub/*.wav 2>/dev/null"); do
       scp "desknix:$f" "$HOME/.local/share/npu-dictate/enroll/$sub/desknix_$(basename "$f")"
     done
   done
   ```
3. Retrain on `worknix` and publish:
   ```sh
   npu-dictate wake enroll --finetune-only --heads-only --mode auto
   publish-wakeword-secrets --models
   ```

## Diagnostics

- **Test a WAV or directory offline:**
  ```sh
  npu-dictate debug wake ~/.local/share/npu-dictate/enroll/hey_puter
  npu-dictate debug wake ~/.local/share/npu-dictate/enroll/negatives
  ```
- **Watch live confirmations, Stage-1.5 rejections, `speaker_score`, and active model paths:**
  ```sh
  journalctl --user -u npu-dictate -f
  ```
- **Verify post-EQ PipeWire AEC routing:**
  ```sh
  pw-link -l | grep -E -B1 -A3 'hey_computer_aec|hey_computer_wake'
  ```
