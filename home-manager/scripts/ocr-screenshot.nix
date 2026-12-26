{
  pkgs,
  scripts,
  helpers,
  config,
  host,
  systemArgs,
  ...
}: let
  hcCopy = helpers.heyComputerCopy;
  hasHeyComputer = config.home-manager.users.${systemArgs.username}.programs.configured.hey-computer.enable or false;
  # Hyprland: helpers.captureRegion (freeze, slurp, grim); macOS: screencapture
  capturesRegion = !host.isDarwin && config.configured.hyprland.enable;
in {
  ocr-screenshot = pkgs.writeShellScript "ocr-screenshot" ''
    WORK=$(mktemp -d "''${XDG_RUNTIME_DIR:-/tmp}/ocr.XXXXXX")
    chmod 700 "$WORK"
    ${
      if capturesRegion
      then ''
        ${helpers.captureRegion}
        trap 'cleanup_freeze; rm -rf "$WORK"' EXIT
      ''
      else ''
        trap 'rm -rf "$WORK"' EXIT
      ''
    }
    TMP_IMG="$WORK/ocr.png"

    if [ "''${1-}" = "sleep-because-rofi" ]; then
      sleep 0.5
    fi

    ${
      if host.isDarwin
      then ''
        if ! /usr/sbin/screencapture -i "$TMP_IMG" || [ ! -f "$TMP_IMG" ]; then
          ${scripts.nixos-notify} -u low -e -h string:synchronous:ocr-cancelled "OCR Cancelled" "No area was selected."
          exit 0
        fi
      ''
      else if capturesRegion
      then ''
        capture_region "$TMP_IMG" || case $? in
          1)
            ${scripts.nixos-notify} -u low -e -h string:synchronous:ocr-cancelled "OCR Cancelled" "No area was selected."
            exit 0
            ;;
          *) exit 1 ;;
        esac
      ''
      else ''
        echo "Unsupported Desktop Environment"
        exit 1
      ''
    }

    if [ -s "$TMP_IMG" ]; then
      TEXT=$(${pkgs.tesseract}/bin/tesseract "$TMP_IMG" stdout -l eng+deu 2>/dev/null)

      if [ -z "$TEXT" ]; then
        ${scripts.nixos-notify} -u low -n nix-mascot-confused -t 3000 "OCR Failed" "No text detected in selection."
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
        RESPONSE="$(${scripts.nixos-notify} -u low -n nix-mascot-with-clipboard -e -t 8000 --action="ask=${hcCopy.ask}" " Copied:" "$PREVIEW" || true)"
        if [[ "$RESPONSE" == "ask" ]]; then
          ${
          if host.isDarwin
          then ''
            ${helpers.heyComputerViewer} --ask --attach "$OCR_TXT" --placeholder "${hcCopy.ask} about OCR text…"
          ''
          else ''
            # Invoke rofi directly (not via scripts.rofi-launch) to avoid a Nix fixpoint cycle with rofi-launch.
            HEY_COMPUTER_ATTACH_FILE="''${OCR_TXT}"$'\n' \
              HEY_COMPUTER_PROMPT_PREFIX="${hcCopy.ask} about OCR text…" \
              ${pkgs.rofi}/bin/rofi \
              -modi ask:${scripts.rofi-ask} \
              -show ask \
              -theme-str 'entry {placeholder:"${hcCopy.askPlaceholder}";}element-icon{enabled:false;}icon-current-entry{enabled:false;}inputbar{padding: 0 0 0 42;}'
          ''
        }
        fi
      ''
      else ''
        ${scripts.nixos-notify} -u low -n nix-mascot-with-clipboard -e -t 3000 " Copied:" "$PREVIEW"
      ''
    }
    fi
  '';
}
