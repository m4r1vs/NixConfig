{
  pkgs,
  scripts,
  helpers,
  config,
  host,
  systemArgs,
  ...
}: let
  hasHeyComputer =
    (!host.isDarwin)
    && (config.home-manager.users.${systemArgs.username}.programs.configured.hey-computer.enable or false);
in {
  ocr-screenshot = pkgs.writeShellScript "ocr-screenshot" ''
    WORK=$(mktemp -d "''${XDG_RUNTIME_DIR:-/tmp}/ocr.XXXXXX")
    chmod 700 "$WORK"
    FREEZE_PID=""
    cleanup_freeze() {
      if [ -n "$FREEZE_PID" ]; then
        kill "$FREEZE_PID" 2>/dev/null || true
        wait "$FREEZE_PID" 2>/dev/null || true
        FREEZE_PID=""
      fi
    }
    trap 'cleanup_freeze; rm -rf "$WORK"' EXIT
    TMP_IMG="$WORK/ocr.png"

    if [ "''${1-}" = "sleep-because-rofi" ]; then
      sleep 0.5
    fi

    ${
      if host.isDarwin
      then ''
        if ! /usr/sbin/screencapture -i "$TMP_IMG" || [ ! -f "$TMP_IMG" ]; then
          ${scripts.nixos-notify} -u low -e -h string:synchronous:ocr-cancelled "OCR Cancelled"
          exit 0
        fi
      ''
      else if config.configured.hyprland.enable
      then ''
        # Capture synchronously instead of hyprshot, which backgrounds grim and
        # exits as soon as slurp closes (racing against 5K PNG writes).
        ${pkgs.hyprpicker}/bin/hyprpicker -r -z -q >/dev/null 2>&1 &
        FREEZE_PID=$!
        sleep 0.15

        if ! GEOM="$(${pkgs.slurp}/bin/slurp -d 2>/dev/null)" || [ -z "$GEOM" ]; then
          cleanup_freeze
          ${scripts.nixos-notify} -u low -e -h string:synchronous:ocr-cancelled "OCR Cancelled"
          exit 0
        fi

        if ! ${pkgs.grim}/bin/grim -g "$GEOM" "$TMP_IMG"; then
          cleanup_freeze
          exit 1
        fi
        cleanup_freeze
      ''
      else if config.configured.i3.enable
      then ''
        if ! ${pkgs.maim}/bin/maim -s "$TMP_IMG"; then
           ${scripts.nixos-notify} -u low -e -h string:synchronous:ocr-cancelled "OCR Cancelled"
           exit 0
        fi
      ''
      else ''
        echo "Unsupported Desktop Environment"
        exit 1
      ''
    }

    if [ -s "$TMP_IMG" ]; then
      TEXT=$(${pkgs.tesseract}/bin/tesseract "$TMP_IMG" stdout -l eng+deu 2>/dev/null)

      if [ -z "$TEXT" ]; then
        ${scripts.nixos-notify} -u low -t 3000 "OCR Failed" "No text detected in selection."
        exit 1
      fi

      printf '%s' "$TEXT" | ${helpers.clipboard.copy}
      ${helpers.playSound "clipboard"}

      # Prepare a short preview
      PREVIEW=$(printf '%s\n' "$TEXT" | head -n 3)
      ${
      if hasHeyComputer
      then ''
        OCR_TXT="$WORK/ocr.txt"
        printf '%s\n' "$TEXT" > "$OCR_TXT"
        chmod 600 "$OCR_TXT"
        RESPONSE="$(${scripts.nixos-notify} -u low -e -t 8000 --action="ask=Ask Computer" " Copied:" "$PREVIEW" || true)"
        if [[ "$RESPONSE" == "ask" ]]; then
          # Invoke rofi directly (not via scripts.rofi-launch) to avoid a Nix fixpoint cycle with rofi-launch.
          HEY_COMPUTER_ATTACH_FILE="''${OCR_TXT}"$'\n' \
            HEY_COMPUTER_PROMPT_PREFIX="Ask Computer about OCR text..." \
            ${pkgs.rofi}/bin/rofi \
            -modi ask:${scripts.rofi-ask} \
            -show ask \
            -theme-str 'entry {placeholder:"Ask Computer...";}element-icon{enabled:false;}icon-current-entry{enabled:false;}inputbar{padding: 0 0 0 42;}'
        fi
      ''
      else ''
        ${scripts.nixos-notify} -u low -e -t 3000 " Copied:" "$PREVIEW"
      ''
    }
    fi
  '';
}
