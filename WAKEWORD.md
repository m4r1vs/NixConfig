# Wakeword Detection & Fine-Tuning (`npu-dictate`)

Always-on wakeword detection (`Hey Computer` and `Hey 'Puter`) runs inside `npu-dictate` and dispatches verified voice commands to `hey-computer`.

## Architecture

1. **Audio capture + PipeWire WebRTC AEC (`home-manager/modules/npu-dictate.nix`):**
   `60-echo-cancel.conf` creates `hey_computer_aec.source` (mono capture, stereo `FL`/`FR` monitor reference on `hey_computer_aec.sink`). Each host pins its mic via `programs.configured.npu-dictate.wake.micNode` (and optionally `aecSinkNode`, e.g. post-EQ speakers on `worknix`).
2. **Stage-1 openWakeWord classifier heads (`hey_computer`, `hey_puter`):**
   Compact 2-layer MLPs trained in `scratch` mode (zero Piper TTS weights) purely on real multi-mic recordings of your voice (`worknix` + `desknix`) against real-mic/AEC negatives and `hard_neg_embeddings.npz`.
3. **Per-host speaker verification (`WeSpeaker CAM++`):**
   Verifies speaker cosine similarity (`speakerThreshold = 0.55`) against a per-host `voiceprint.json`. Each microphone has its own acoustic cluster in CAM++ embedding space, so voiceprints are **per-host**, while the `.onnx` wakeword heads are **shared across hosts**.
4. **Stage-2 Whisper transcript verification:**
   Confirms the captured clip starts with an assistant greeting/prefix (`commands.rules.assistant.phrases` + dialect safety net in `npu-dictate`) before submitting to `hey-computer`.
5. **Declarative encrypted storage (`nixos-modules/wakeword-secrets.nix`):**
   - `secrets/npu-dictate-hey-computer.onnx.age` & `secrets/npu-dictate-hey-puter.onnx.age` — encrypted for all personal wakeword hosts (`wakewordKeys` in `secrets/secrets.nix`).
   - `secrets/npu-dictate-voiceprint-<hostname>.age` — encrypted per host (optional; hosts without one still build and run cleanly).
   - **Mtime precedence:** `npu-dictate` compares mtime between `~/.local/share/npu-dictate/...` and `/run/agenix/...`. A local training run overrides `/run/agenix/` immediately for live testing; once published and deployed via `rebuild`, the freshly decrypted `/run/agenix/` files supersede older local copies automatically.

## Handling a False Positive (One-Click)

Whenever a false positive occurs, `npu-dictate` automatically keeps the last 12 initial trigger clips in ephemeral tmpfs (`$XDG_RUNTIME_DIR/npu-dictate/recent-triggers/`, mode `0600`, wiped on reboot).

1. Open Rofi (`SUPER + Space`) and run **"Finetune Wakeword Model after false-positive"**.
2. In the background, `wakeword-finetune-fp` automatically:
   - Moves the latest trigger clip into `~/.local/share/npu-dictate/enroll/negatives/fp_<ts>_<head>.wav`.
   - Shows a transient `"Training..."` notification with live progress lines while running `npu-dictate wake enroll --finetune-only --mode scratch` and reloading the daemon.
   - Re-encrypts both `.onnx` heads into `secrets/` via `publish-wakeword-secrets --models`.
   - Commits only those two `.age` files in `NixConfig`.
   - Pings with a completion notification showing the new held-out validation metrics.
3. Push `NixConfig` (`git push origin main`) when ready so other hosts receive the updated models on their next `rebuild`.

> **Note:** Run the one-click script on your primary training host (`worknix`), where the full merged multi-mic `~/.local/share/npu-dictate/enroll/` dataset lives. The script refuses to retrain if fewer than 10 positive clips per head exist locally.

## Further Fine-Tuning & Improving Recall

### Recording more positive takes (varied rooms, distances, or accents)

Append new takes without `--replace` so existing recordings stay intact:

```sh
npu-dictate wake record hey_puter --takes 10 --no-train
npu-dictate wake record hey_computer --takes 10 --no-train
npu-dictate wake enroll --finetune-only --mode scratch
```

- Say **only** the isolated wakeword per take (stop right after `"Puter"` / `"Computer"`). `finetune_user.py` aligns the positive window to the end of the speech island and automatically splices fluent continuations on 50% of augmentations.
- Vary speed, volume, and distance (fast, relaxed, quiet, leaning back, off-axis, command-leading intonation). Avoid loud spoken TV/YouTube voices during positive takes.

### Recording more hard negatives (media / spoken confusers)

- **YouTube / podcast / speaker audio** (play varied DE + EN audio through your speakers with AEC active, without saying your wakewords):
  ```sh
  npu-dictate wake collect-negatives --seconds 120
  ```
- **Spoken confuser phrases in your own voice** (`"Hey Peter"`, `"Hey, put a note..."`, `"Hey, super"`, `"Butter"`, etc.):
  ```sh
  npu-dictate wake record negatives --takes 7
  ```

### Comparing training modes

`finetune_user.py` automatically holds out 20% of positive takes (when `>= 10` exist) and reports unseen validation recall (`val(...)`), `user_neg_max`, and `bank_p99`:

```sh
npu-dictate wake enroll --finetune-only --mode scratch     # default for >=12 takes (zero TTS bias)
npu-dictate wake enroll --finetune-only --mode warm-free   # base ONNX init, anchor_lambda = 0
npu-dictate wake enroll --finetune-only --mode finetune    # L2-anchored fine-tune (for <12 takes)
```

### Merging recordings from a second host (`desknix`)

1. Record into a staging directory on the other host with `--no-train`:
   ```sh
   npu-dictate wake record hey_puter --takes 15 --no-train --recordings-dir ~/desknix-enroll
   npu-dictate wake record hey_computer --takes 15 --no-train --recordings-dir ~/desknix-enroll
   npu-dictate wake record negatives --takes 7 --no-train --recordings-dir ~/desknix-enroll
   ```
2. Copy into `worknix`'s `~/.local/share/npu-dictate/enroll/` with a `<host>_` prefix (do **not** mix another host's `voiceprint/` into `worknix`'s `enroll/voiceprint/`):
   ```sh
   for sub in hey_puter hey_computer negatives; do
     for f in $(ssh desknix "ls ~/desknix-enroll/$sub/*.wav 2>/dev/null"); do
       scp "desknix:$f" "$HOME/.local/share/npu-dictate/enroll/$sub/desknix_$(basename "$f")"
     done
   done
   ```
3. Retrain once on `worknix` and publish:
   ```sh
   npu-dictate wake enroll --finetune-only --mode scratch
   publish-wakeword-secrets --models
   ```
4. Commit and push `NixConfig`, then run `rebuild` on each host.

## Onboarding a Brand-New Host (`futurenix`)

1. Enable `configured.wakewordSecrets.enable = true;` in `hosts/futurenix/default.nix` and pin `programs.configured.npu-dictate.wake.micNode` to its primary PipeWire mic node.
2. Add `futurenix`'s `/etc/ssh/ssh_host_ed25519_key.pub` to `wakewordKeys` in `secrets/secrets.nix`, rekey existing secrets (`cd secrets && agenix -r`), commit/push, and run `rebuild` on `futurenix`. Shared wakeword heads activate immediately.
3. Record `futurenix`'s per-host speaker voiceprint (4 VAD-trimmed sentences, ~20 s):
   ```sh
   npu-dictate wake record voiceprint --replace
   ```
4. Add `"npu-dictate-voiceprint-futurenix.age".publicKeys = [ marius futurenix ];` to `secrets/secrets.nix`, run:
   ```sh
   publish-wakeword-secrets --voiceprint
   ```
   and commit/push `NixConfig`.

## Diagnostics & Tuning

- **Test a WAV or directory offline** (shows per-file trigger peaks and speaker similarity):
  ```sh
  npu-dictate debug wake ~/.local/share/npu-dictate/enroll/hey_puter
  npu-dictate debug wake ~/.local/share/npu-dictate/enroll/negatives
  ```
- **Watch live triggers, `speaker_score`, near-misses, and active model paths:**
  ```sh
  journalctl --user -u npu-dictate -f
  ```
- **Inspect PipeWire AEC routing:**
  ```sh
  pw-link -l | grep -E -B1 -A3 'hey_computer_aec|hey_computer_wake'
  ```
- **Thresholds (`home-manager/modules/npu-dictate.nix`):**
  - `headThreshold` (`0.78` when agenix models are active) sets both the default threshold and the minimum floor over `calibration.json`.
  - `speakerThreshold` (`0.55`) gates triggers by CAM++ voiceprint similarity.
