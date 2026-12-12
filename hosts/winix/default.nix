{
  lib,
  pkgs,
  systemArgs,
  ...
}: {
  wsl = {
    enable = true;
    defaultUser = systemArgs.username;
    interop = {
      includePath = false;
      # Re-register WSLInterop via systemd-binfmt so .exe wrappers survive
      # distro restarts inside a persistent WSL VM.
      register = true;
    };
    wslConf.boot.initTimeout = 60000;
  };

  # Advertise winix.local on the LAN over WSL2 mirrored networking (Windows
  # Dnscache does not respond to LAN mDNS queries for <hostname>.local).
  # Ignore WSL2's loopback interfaces (lo carries 10.255.255.254, which causes
  # Avahi to join mDNS on it) and keep Avahi IPv4-only so mirrored Wi-Fi flaps
  # and rotating IPv6 addresses don't trigger a winix-2.local hostname conflict.
  configured.mdns.enable = true;
  services.avahi.settings.server = {
    deny-interfaces = ["lo" "loopback0"];
    use-ipv6 = false;
  };

  # Keep user@1000.service (and /run/user/1000 + tmux child pane scopes) alive
  # after WSL's initial /bin/login PAM session closes.
  users.users.${systemArgs.username}.linger = true;

  # Allow dynamically linked servers installed from Windows (e.g. Antigravity remote server) to run
  programs.nix-ld.enable = true;

  boot.loader.systemd-boot.enable = lib.mkForce false;

  environment = {
    sessionVariables.BROWSER = "xdg-open";
    systemPackages = with pkgs;
    # Use the Windows OpenSSH (and its agent) from inside WSL
      map (name: writeShellScriptBin name ''exec /mnt/c/WINDOWS/System32/OpenSSH/${name}.exe "$@"'')
      ["ssh" "scp" "sftp" "ssh-add" "ssh-agent" "ssh-keygen" "ssh-keyscan"]
      ++ [
        win32yank
        (writeShellScriptBin "op" ''
          # Forward all OP_* variables to the Windows 1Password CLI
          mapfile -d "" -t op_env_vars < <(env -0 | grep -z '^OP_' | cut -z -d= -f1)
          if ((''${#op_env_vars[@]})); then
            export WSLENV="''${WSLENV:+$WSLENV:}$(IFS=:; echo "''${op_env_vars[*]}")"
          fi
          exec /mnt/c/Users/mariu/AppData/Local/Microsoft/WinGet/Links/op.exe "$@"
        '')
        (writeShellScriptBin "xdg-open" ''
          set -euo pipefail
          if [ "$#" -lt 1 ]; then
            echo "Usage: xdg-open <url|file>" >&2
            exit 1
          fi
          target="$1"
          if [[ "$target" != *://* && "$target" != mailto:* ]]; then
            if [ -e "$target" ]; then
              target=$(/bin/wslpath -w "$(${coreutils}/bin/realpath -- "$target")")
            else
              target=$(/bin/wslpath -w "$target")
            fi
          fi
          # Pass target via WSLENV so PowerShell never parses URL characters (&, ?, $, quotes)
          export XDG_OPEN_TARGET="$target"
          export WSLENV="''${WSLENV:+$WSLENV:}XDG_OPEN_TARGET"
          exec /mnt/c/Windows/System32/WindowsPowerShell/v1.0/powershell.exe \
            -NoProfile -NonInteractive -WindowStyle Hidden \
            -Command 'Start-Process -FilePath $env:XDG_OPEN_TARGET'
        '')
      ];
  };

  system = {
    nixos.label = systemArgs.hostname + ".niveri.dev";
  };
}
