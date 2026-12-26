{
  pkgs,
  scripts,
  helpers,
  host,
  lib,
  systemArgs,
  ...
}: let
  sshBin =
    if host.isDarwin
    then "/usr/bin/ssh"
    else "${pkgs.openssh}/bin/ssh";
in {
  rofi-ssh = helpers.mkScript {
    name = "rofi-ssh";
    runtimeInputs = [pkgs.coreutils];
    text =
      # bash
      ''
        current_host=${lib.escapeShellArg systemArgs.hostname}
        ssh_dir="$HOME/.ssh"
        ssh_config="$ssh_dir/config"

        declare -A visited_files=()
        declare -A seen_hosts=()
        raw_hosts=()
        ${lib.optionalString (!host.isDarwin) "declare -A users=() hostnames=()"}

        parse_ssh_config() {
          local file="$1"
          local real=""
          [ -r "$file" ] || return 0
          real=$(realpath -e -- "$file" 2>/dev/null || printf '%s' "$file")
          if [ -n "''${visited_files[$real]+x}" ]; then
            return 0
          fi
          visited_files["$real"]=1

          local line keyword rest inc inc_path match token
          local -a tokens=()
          ${lib.optionalString (!host.isDarwin) "local -a block=()"}
          while IFS= read -r line || [ -n "$line" ]; do
            # Strip comments and surrounding whitespace
            line="''${line%%#*}"
            line="''${line#"''${line%%[![:space:]]*}"}"
            line="''${line%"''${line##*[![:space:]]}"}"
            [ -n "$line" ] || continue

            # Split first keyword (whitespace or '=' delimiter)
            if [[ "$line" =~ ^([A-Za-z]+)[[:space:]=]+(.*)$ ]]; then
              keyword="''${BASH_REMATCH[1],,}"
              rest="''${BASH_REMATCH[2]}"
            else
              continue
            fi

            case "$keyword" in
              include)
                read -ra tokens <<< "$rest"
                for inc in "''${tokens[@]}"; do
                  inc="''${inc#\"}"
                  inc="''${inc%\"}"
                  if [[ "$inc" == \~/* ]]; then
                    inc_path="$HOME/''${inc#\~/}"
                  elif [[ "$inc" == /* ]]; then
                    inc_path="$inc"
                  else
                    inc_path="$ssh_dir/$inc"
                  fi
                  shopt -s nullglob
                  for match in $inc_path; do
                    if [ -f "$match" ]; then
                      parse_ssh_config "$match"
                    fi
                  done
                  shopt -u nullglob
                done
                ;;
              host)
                read -ra tokens <<< "$rest"
                ${lib.optionalString (!host.isDarwin) "block=(\"\${tokens[@]//\\\"/}\")"}
                for token in "''${tokens[@]}"; do
                  token="''${token#\"}"
                  token="''${token%\"}"
                  case "$token" in
                    "" | *'*'* | *'?'* | !*) continue ;;
                  esac
                  if [ "$token" = "$current_host" ] || [ "$token" = "''${current_host}.local" ]; then
                    continue
                  fi
                  if [ -z "''${seen_hosts[$token]+x}" ]; then
                    seen_hosts["$token"]=1
                    raw_hosts+=("$token")
                  fi
                done
                ;;
              ${lib.optionalString (!host.isDarwin) ''
          # Where they lead to. As in ssh, the first one counts
          match)
            block=()
            ;;
          user | hostname)
            rest="''${rest//\"/}"
            for token in "''${block[@]}"; do
              if [ "$keyword" = user ]; then
                users[$token]="''${users[$token]:-$rest}"
              else
                hostnames[$token]="''${hostnames[$token]:-''${rest//%h/$token}}"
              fi
            done
            ;;
        ''}
            esac
          done < "$file"
        }

        parse_ssh_config "$ssh_config"

        # Drop redundant `<name>.local` aliases when `<name>` is also configured
        hosts=()
        for h in "''${raw_hosts[@]}"; do
          base="''${h%.local}"
          if [[ "$h" == *.local ]] && [ -n "$base" ] && [ -n "''${seen_hosts[$base]+x}" ]; then
            continue
          fi
          hosts+=("$h")
        done

        if [ "''${#hosts[@]}" -eq 0 ]; then
          ${scripts.nixos-notify} -u low -n nix-mascot-confused -t 2000 -e "SSH" "No configured hosts found in ~/.ssh/config" || true
          exit 0
        fi

        ${
          if host.isDarwin
          then ''
            chosen=$(
              printf '%s\n' "''${hosts[@]}" | ${pkgs.rofi}/bin/rofi -dmenu -i -p "SSH" \
                -theme-str 'entry{placeholder:"SSH into a Remote...";}element-icon{enabled:false;}icon-current-entry{enabled:false;}inputbar{padding: 0 0 0 42;}mainbox{padding: 38% 42%;}' || true
            )
          ''
          else ''
            ${helpers.rofiView "ssh"}
            chosen=$(
              for h in "''${hosts[@]}"; do
                target="''${users[$h]:+''${users[$h]}@}''${hostnames[$h]:-$h}"
                [ "$target" != "$h" ] || target="''${USER:+$USER@}$h"
                printf '%s\000hint\037%s\n' "$h" "$target"
              done | ${pkgs.rofi}/bin/rofi -dmenu -i "''${rofi_view[@]}" || true
            )
          ''
        }

        # Trim whitespace
        chosen="''${chosen#"''${chosen%%[![:space:]]*}"}"
        chosen="''${chosen%"''${chosen##*[![:space:]]}"}"
        [ -n "$chosen" ] || exit 0

        # Ensure selection is one of the known configured hosts
        if [ -z "''${seen_hosts[$chosen]+x}" ]; then
          ${scripts.nixos-notify} -u low -n nix-mascot-confused -t 2000 -e "SSH" "Unknown host: $chosen" || true
          exit 0
        fi

        case "$chosen" in
          windows | windows.local)
            # Native Windows OpenSSH runs PowerShell 7 (no POSIX shell / tmux)
            exec ${pkgs.ghostty}/bin/ghostty --title="ssh $chosen" -e ${sshBin} -- "$chosen"
            ;;
          *)
            # Auto-attach to a running tmux session if one exists; otherwise start a login shell.
            remote_cmd='PATH="$PATH:$HOME/.nix-profile/bin:$HOME/.local/state/nix/profile/bin:/etc/profiles/per-user/''${USER:-$(id -un)}/bin:/run/current-system/sw/bin:/opt/homebrew/bin:/usr/local/bin"; if command -v tmux >/dev/null 2>&1 && tmux has-session 2>/dev/null; then exec tmux attach; else exec "''${SHELL:-/bin/sh}" -l; fi'
            exec ${pkgs.ghostty}/bin/ghostty --title="ssh $chosen" -e ${sshBin} -t -- "$chosen" "$remote_cmd"
            ;;
        esac
      '';
  };
}
