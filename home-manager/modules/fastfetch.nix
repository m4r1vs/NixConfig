{
  host,
  lib,
  pkgs,
  config,
  ...
}:
with lib; let
  cfg = config.programs.configured.fastfetch;
  inherit (host) isDarwin;
in {
  options.programs.configured.fastfetch = {
    enable = mkEnableOption "Configure FastFetch system info fetcher";
  };
  config = mkIf cfg.enable {
    programs.fastfetch = {
      enable = true;
      # The full build pulls in imagemagick, chafa and vulkan
      package = mkIf host.isHeadless pkgs.fastfetch-unwrapped;
      settings = {
        logo = {
          type = "builtin";
          source =
            if isDarwin
            then "macos"
            else "NixOS";
          color = lib.mkIf (!isDarwin) {
            "1" = "green";
            "2" = "red";
          };
          padding = {
            top = 4;
            right = 6;
            left = 2;
          };
        };
        modules = [
          "break"
          {
            type = "custom";
            format = "{#90}┌─────────────────────────────Hardware─────────────────────────────┐{#}";
          }
          {
            type = "host";
            key = "󰟀 PC";
            keyColor = "green";
          }
          {
            type = "cpu";
            key = "├";
            showPeCoreCount = true;
            keyColor = "green";
          }
          {
            type = "gpu";
            key = "├";
            detectionMethod = "pci";
            keyColor = "green";
          }
          {
            type = "display";
            key = "├󱄄";
            keyColor = "green";
          }
          {
            type = "disk";
            key = "├󰋊";
            keyColor = "green";
          }
          {
            type = "memory";
            key = "├";
            keyColor = "green";
          }
          {
            type = "battery";
            key = "├󱊣";
            keyColor = "green";
          }
          {
            type = "swap";
            key = "├󰓡";
            keyColor = "green";
          }
          {
            type = "custom";
            format = "{#90}└──────────────────────────────────────────────────────────────────┘{#}";
          }
          "break"
          {
            type = "custom";
            format = "{#90}┌─────────────────────────────Software─────────────────────────────┐{#}";
          }
          {
            type = "os";
            key =
              if isDarwin
              then "󰀵 OS"
              else "󱄅 OS";
            keyColor = "blue";
          }
          {
            type = "command";
            key = "├󰘬";
            keyColor = "blue";
            text = ''
              if git -C "${host.flakePath}" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
                branch=$(git -C "${host.flakePath}" branch --show-current 2>/dev/null)
                [ -n "$branch" ] || branch=$(git -C "${host.flakePath}" rev-parse --short HEAD 2>/dev/null || echo "HEAD")
                upstream=$(git -C "${host.flakePath}" remote get-url origin 2>/dev/null || echo "local")
                echo "$branch at $upstream"
              elif [ -r /run/current-system/nixos-version ]; then
                echo "nixos $(${pkgs.coreutils}/bin/cat /run/current-system/nixos-version)"
              else
                echo "remote flake"
              fi
            '';
          }
          {
            type = "kernel";
            key = "├";
            keyColor = "blue";
          }
          {
            type = "wm";
            key = "├";
            keyColor = "blue";
          }
          {
            type = "de";
            key = " DE";
            keyColor = "blue";
          }
          {
            type = "terminal";
            key = "├";
            keyColor = "blue";
          }
          {
            type = "shell";
            key = "├";
            keyColor = "blue";
          }
          {
            type = "packages";
            key = "├󰏖";
            keyColor = "blue";
          }
          {
            type = "wmtheme";
            key = "├󰉼";
            keyColor = "blue";
          }
          {
            type = "font";
            key = "├";
            keyColor = "blue";
          }
          {
            type = "cursor";
            key = "├󰇀";
            keyColor = "blue";
          }
          {
            type = "custom";
            key = "├󰸌";
            keyColor = "blue";
            format = "Flexoki {#30}●{#31}●{#32}●{#33}●{#34}●{#35}●{#36}●{#37}●";
          }
          {
            type = "custom";
            format = "{#90}└──────────────────────────────────────────────────────────────────┘{#}";
          }
          "break"
          {
            type = "custom";
            format = "{#90}┌───────────────────────Age / Uptime / Update──────────────────────┐{#}";
          }
          {
            type = "command";
            key = "󱦟 OS Age";
            keyColor = "magenta";
            text = ''
              now=$(${pkgs.coreutils}/bin/date +%s)
              btime=$(${pkgs.coreutils}/bin/stat -c %W / 2>/dev/null || echo 0)
              case "$btime" in ""|-|0) btime=$(${pkgs.coreutils}/bin/stat -c %Y /nix/var/nix/profiles/system-1-link 2>/dev/null || echo 0) ;; esac
              if [ "$btime" -gt 0 ] 2>/dev/null; then
                echo "$(( (now - btime) / 86400 )) days"
              else
                echo "n/a"
              fi
            '';
          }
          {
            type = "uptime";
            key = "󱫐 Uptime";
            keyColor = "magenta";
          }
          {
            type = "command";
            key = " Update";
            keyColor = "magenta";
            text = ''
              now=$(${pkgs.coreutils}/bin/date +%s)
              mtime=$(${pkgs.coreutils}/bin/stat -c %Y "${host.flakePath}/flake.lock" 2>/dev/null || ${pkgs.coreutils}/bin/stat -c %Y /nix/var/nix/profiles/system 2>/dev/null || ${pkgs.coreutils}/bin/stat -c %Y /run/current-system 2>/dev/null || echo 0)
              if [ "$mtime" -gt 0 ] 2>/dev/null; then
                d=$(( (now - mtime) / 86400 ))
                if [ "$d" -gt 0 ]; then
                  echo "$d day(s) ago"
                else
                  echo "$(( (now - mtime) / 3600 )) hour(s) ago"
                fi
              else
                echo "n/a"
              fi
            '';
          }
          {
            type = "custom";
            format = "{#90}└──────────────────────────────────────────────────────────────────┘{#}";
          }
          "break"
        ];
      };
    };
  };
}
