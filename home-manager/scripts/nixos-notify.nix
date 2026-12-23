{
  helpers,
  host,
  lib,
  pkgs,
  systemArgs,
  ...
}: let
  wslToastScript = ''
    $ErrorActionPreference = 'SilentlyContinue'
    [Windows.UI.Notifications.ToastNotificationManager, Windows.UI.Notifications, ContentType = WindowsRuntime] | Out-Null
    [Windows.Data.Xml.Dom.XmlDocument, Windows.Data.Xml.Dom.XmlDocument, ContentType = WindowsRuntime] | Out-Null
    $esc = { param($s) [System.Security.SecurityElement]::Escape([string]$s) }
    $title = & $esc $env:WSL_NOTIFY_TITLE
    $body = & $esc $env:WSL_NOTIFY_BODY
    $app = & $esc $env:WSL_NOTIFY_APP
    $bodyXml = if ($body) { "<text>$body</text>" } else { "" }
    $attrXml = if ($app) { "<text placement='attribution'>$app</text>" } else { "" }
    $imgXml = if ($env:WSL_NOTIFY_ICON) {
      $uri = ([System.Uri]$env:WSL_NOTIFY_ICON).AbsoluteUri
      "<image placement='appLogoOverride' src='$(& $esc $uri)'/>"
    } else { "" }
    $audioXml = if ($env:WSL_NOTIFY_URGENCY -eq 'low') { "<audio silent='true'/>" } else { "" }
    $xmlStr = "<toast><visual><binding template='ToastGeneric'>$imgXml<text>$title</text>$bodyXml$attrXml</binding></visual>$audioXml</toast>"
    $xml = New-Object Windows.Data.Xml.Dom.XmlDocument
    $xml.LoadXml($xmlStr)
    $toast = New-Object Windows.UI.Notifications.ToastNotification $xml
    if ($env:WSL_NOTIFY_TAG) {
      $cleanTag = ($env:WSL_NOTIFY_TAG -replace '[^A-Za-z0-9._-]', '_')
      if ($cleanTag.Length -gt 64) { $cleanTag = $cleanTag.Substring(0, 64) }
      if ($cleanTag) {
        $toast.Tag = $cleanTag
        $toast.Group = 'wsl-notify'
      }
    }
    if ($env:WSL_NOTIFY_TRANSIENT -eq '1') { $toast.ExpiresOnReboot = $true }
    $ms = 0
    if ([int]::TryParse($env:WSL_NOTIFY_EXPIRE_MS, [ref]$ms) -and $ms -gt 0) {
      $toast.ExpirationTime = [DateTimeOffset]::Now.AddMilliseconds($ms)
    }
    if ($env:WSL_NOTIFY_URGENCY -eq 'critical') {
      $toast.Priority = [Windows.UI.Notifications.ToastNotificationPriority]::High
    }
    $notifier = [Windows.UI.Notifications.ToastNotificationManager]::CreateToastNotifier('Microsoft.WSL')
    if ($notifier.Setting -ne [Windows.UI.Notifications.NotificationSetting]::Enabled) {
      $notifier = [Windows.UI.Notifications.ToastNotificationManager]::CreateToastNotifier('Microsoft.WindowsTerminal_8wekyb3d8bbwe!App')
    }
    $notifier.Show($toast)
  '';
in {
  nixos-notify = helpers.mkScript {
    name = "nixos-notify";
    text =
      if host.isDarwin
      then
        # bash
        ''
          # DarwinShims takes notify-send's arguments. It has its own icons for
          # the mascots; the PNGs are for when macOS does not allow those.
          if XDG_DATA_DIRS="${pkgs.nix-mascot-icons}/share''${XDG_DATA_DIRS:+:$XDG_DATA_DIRS}" \
            ${pkgs.darwin-shims}/bin/darwin-shims notify --app-name="${systemArgs.hostname}" "$@"; then
            exit 0
          fi

          # It could not show it, e.g. because notifications are not allowed yet:
          # fall back to a plain one from AppleScript, without answers to --action.
          # Skip options (and their values),
          # the first positional is the summary, the second the body.
          pos=()
          while [ "$#" -gt 0 ]; do
            case "$1" in
              -u | -t | -a | -i | -n | -c | -h | -A | -r | --urgency | --expire-time | --app-name | --icon | --app-icon | --category | --hint | --action | --replace-id)
                # A trailing option has no value; `shift 2` would then fail
                # without shifting and the loop would never end
                if [ "$#" -ge 2 ]; then
                  shift 2
                else
                  shift
                fi
                ;;
              --*=* | -e | -p | -w | --transient | --print-id | --wait)
                shift
                ;;
              --)
                shift
                pos+=("$@")
                break
                ;;
              *)
                pos+=("$1")
                shift
                ;;
            esac
          done

          # Values are passed as argv, so quotes in them need no escaping
          /usr/bin/osascript - "''${pos[0]:-${systemArgs.hostname}}" "''${pos[1]:-}" <<'APPLESCRIPT'
          on run argv
            if item 2 of argv is "" then
              display notification (item 1 of argv) with title "${systemArgs.hostname}"
            else
              display notification (item 2 of argv) with title (item 1 of argv)
            end if
          end run
          APPLESCRIPT
        ''
      else if host.isWSL
      then
        # bash
        ''
          app_name="${systemArgs.hostname}"
          urgency="normal"
          expire_ms=""
          transient="0"
          tag=""
          icon=""
          wait_flag="0"
          pos=()

          parse_hint() {
            case "$1" in
              string:synchronous:*)
                tag="''${1#string:synchronous:}"
                ;;
            esac
          }

          while [ "$#" -gt 0 ]; do
            case "$1" in
              -a | --app-name)
                if [ "$#" -ge 2 ]; then
                  app_name="$2"
                  shift 2
                else
                  shift
                fi
                ;;
              --app-name=*)
                app_name="''${1#*=}"
                shift
                ;;
              -u | --urgency)
                if [ "$#" -ge 2 ]; then
                  urgency="$2"
                  shift 2
                else
                  shift
                fi
                ;;
              --urgency=*)
                urgency="''${1#*=}"
                shift
                ;;
              -t | --expire-time)
                if [ "$#" -ge 2 ]; then
                  expire_ms="$2"
                  shift 2
                else
                  shift
                fi
                ;;
              --expire-time=*)
                expire_ms="''${1#*=}"
                shift
                ;;
              -h | --hint)
                if [ "$#" -ge 2 ]; then
                  parse_hint "$2"
                  shift 2
                else
                  shift
                fi
                ;;
              --hint=*)
                parse_hint "''${1#*=}"
                shift
                ;;
              -r | --replace-id)
                if [ "$#" -ge 2 ]; then
                  tag="replace-$2"
                  shift 2
                else
                  shift
                fi
                ;;
              --replace-id=*)
                tag="replace-''${1#*=}"
                shift
                ;;
              -i | -n | --icon | --app-icon)
                if [ "$#" -ge 2 ]; then
                  icon="$2"
                  shift 2
                else
                  shift
                fi
                ;;
              --icon=* | --app-icon=*)
                icon="''${1#*=}"
                shift
                ;;
              -c | -A | --category | --action)
                if [ "$#" -ge 2 ]; then
                  shift 2
                else
                  shift
                fi
                ;;
              --category=* | --action=*)
                shift
                ;;
              -e | --transient)
                transient="1"
                shift
                ;;
              -w | --wait)
                wait_flag="1"
                shift
                ;;
              -p | --print-id)
                shift
                ;;
              --)
                shift
                pos+=("$@")
                break
                ;;
              -*)
                shift
                ;;
              *)
                pos+=("$1")
                shift
                ;;
            esac
          done

          title="''${pos[0]:-${systemArgs.hostname}}"
          body="''${pos[1]:-}"

          # Windows ToastGeneric only renders Windows-accessible raster images (not SVGs or theme names)
          win_icon=""
          if [ -n "$icon" ] && [ -f "$icon" ]; then
            case "''${icon,,}" in
              /mnt/?/*.png | /mnt/?/*.jpg | /mnt/?/*.jpeg | /mnt/?/*.bmp | /mnt/?/*.ico)
                win_icon=$(/bin/wslpath -w "$icon" 2>/dev/null || true)
                ;;
            esac
          fi

          export WSL_NOTIFY_TITLE="$title"
          export WSL_NOTIFY_BODY="$body"
          export WSL_NOTIFY_APP="$app_name"
          export WSL_NOTIFY_URGENCY="$urgency"
          export WSL_NOTIFY_TAG="$tag"
          export WSL_NOTIFY_EXPIRE_MS="$expire_ms"
          export WSL_NOTIFY_TRANSIENT="$transient"
          export WSL_NOTIFY_ICON="$win_icon"
          export WSLENV="''${WSLENV:+$WSLENV:}WSL_NOTIFY_TITLE:WSL_NOTIFY_BODY:WSL_NOTIFY_APP:WSL_NOTIFY_URGENCY:WSL_NOTIFY_TAG:WSL_NOTIFY_EXPIRE_MS:WSL_NOTIFY_TRANSIENT:WSL_NOTIFY_ICON"

          if [ "$wait_flag" = "1" ]; then
            /mnt/c/Windows/System32/WindowsPowerShell/v1.0/powershell.exe \
              -NoProfile -NonInteractive -InputFormat None -WindowStyle Hidden \
              -Command ${lib.escapeShellArg wslToastScript} </dev/null >/dev/null 2>&1 || true
          else
            /mnt/c/Windows/System32/WindowsPowerShell/v1.0/powershell.exe \
              -NoProfile -NonInteractive -InputFormat None -WindowStyle Hidden \
              -Command ${lib.escapeShellArg wslToastScript} </dev/null >/dev/null 2>&1 &
          fi
        ''
      else if host.isHeadless
      then
        # bash
        ''
          # No desktop notification daemon on servers or installer ISOs
          exit 0
        ''
      else
        # bash
        ''
          ${pkgs.libnotify}/bin/notify-send --app-name="${systemArgs.hostname}" "$@"
        '';
  };
}
