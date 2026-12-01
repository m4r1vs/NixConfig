{
  host,
  lib,
  config,
  inputs,
  pkgs,
  scripts,
  ...
}:
with lib; let
  cfg = config.programs.configured.yazi;
  inherit (host) isDarwin isDesktop;
  hasHeyComputer = (!isDarwin) && config.programs.configured.hey-computer.enable;
  xdgOpen = "${pkgs.xdg-utils}/bin/xdg-open";
  yaziAsk = pkgs.writeShellScript "yazi-ask" ''
    set -euo pipefail
    if [ "$#" -eq 0 ]; then
      exec ${scripts.rofi-launch} ask
    fi

    files=()
    images=()
    for arg in "$@"; do
      if [ $(( ''${#files[@]} + ''${#images[@]} )) -ge 8 ]; then
        break
      fi
      abs=$(${pkgs.coreutils}/bin/realpath -s -- "$arg" 2>/dev/null || printf '%s' "$arg")
      if [ ! -f "$abs" ] || [ ! -s "$abs" ]; then
        continue
      fi
      mime=$(${pkgs.file}/bin/file --brief --mime-type -- "$abs" 2>/dev/null || true)
      size=$(${pkgs.coreutils}/bin/stat -c '%s' -- "$abs" 2>/dev/null || printf '0')
      case "$mime" in
        image/png|image/jpeg|image/gif|image/webp)
          if [ "$size" -le 10485760 ]; then
            images+=("$abs")
          fi
          ;;
        *)
          if [ "$size" -le 524288 ] \
            && LC_ALL=C ${pkgs.gnugrep}/bin/grep -Iq . -- "$abs" \
            && ${pkgs.glibc.bin}/bin/iconv -f UTF-8 -t UTF-8 -- "$abs" >/dev/null 2>&1; then
            files+=("$abs")
          fi
          ;;
      esac
    done

    count=$(( ''${#files[@]} + ''${#images[@]} ))
    if [ "$count" -eq 0 ]; then
      ${scripts.nixos-notify} -u low -e -t 3000 "Ask Computer" "Select a non-empty UTF-8 text file (≤512 KiB) or PNG/JPEG/WebP/GIF image"
      exit 0
    fi

    attach_files=""
    if [ "''${#files[@]}" -gt 0 ]; then
      attach_files="$(printf '%s\n' "''${files[@]}")"$'\n'
    fi

    attach_images=""
    if [ "''${#images[@]}" -gt 0 ]; then
      attach_images="$(printf '%s\n' "''${images[@]}")"$'\n'
    fi

    if [ "$count" -eq 1 ]; then
      single="''${files[0]:-''${images[0]}}"
      name=$(${pkgs.coreutils}/bin/basename -- "$single")
      prompt_prefix="Ask Computer about ''${name}..."
    else
      prompt_prefix="Ask Computer about ''${count} files..."
    fi

    export HEY_COMPUTER_ATTACH_FILE="$attach_files"
    export HEY_COMPUTER_ATTACH_IMAGE="$attach_images"
    export HEY_COMPUTER_PROMPT_PREFIX="$prompt_prefix"
    exec ${scripts.rofi-launch} ask
  '';
in {
  options.programs.configured.yazi = {
    enable = mkEnableOption "Terminal File Manager";
  };
  config = mkIf cfg.enable {
    programs.yazi = {
      enable = true;
      shellWrapperName = "y";
      enableZshIntegration = true;
      keymap = {
        mgr.prepend_keymap =
          [
            {
              run = ''shell 'printf "Mode Bits: "; read ans; chmod $ans "$@"' --block --confirm'';
              on = "=";
              desc = "chmod";
            }
            {
              run = "escape";
              on = ["<Esc>"];
            }
            {
              on = "l";
              run = "plugin smart-enter";
              desc = "Enter the child directory, or open the file";
            }
            {
              on = "T";
              run = "plugin toggle-pane max-preview";
              desc = "Maximize or restore the preview pane";
            }
            {
              on = "f";
              run = "plugin jump-to-char";
              desc = "Jump to char";
            }
            {
              on = "<C-z>";
              run = "plugin zoxide";
              desc = "Open Zoxide";
            }
            {
              on = "<C-g>";
              run = "plugin vcs-files";
              desc = "Show Git file changes";
            }
            {
              on = "M";
              run = "plugin mount";
              desc = "Show mounted drives";
            }
          ]
          ++ (optionals isDarwin [
            {
              on = "Y";
              run = ["yank" "plugin clippy"];
              desc = "Yank to System Clipboard";
            }
          ])
          ++ optionals hasHeyComputer [
            {
              on = "A";
              run = ''shell '${yaziAsk} "$@"' --orphan'';
              desc = "Ask Computer";
            }
          ]
          ++ optionals isDesktop [
            {
              on = "<C-n>";
              run = ''shell '${lib.getExe pkgs.ripdrag} -a -x "$@"' --orphan'';
              desc = "Drag and drop files";
            }
          ];
      };
      settings = {
        tasks = {
          image_alloc = 0;
          image_bound = [20000 20000]; # roughly 200 Megapixel
        };
        preview = {
          max_width = 1200;
          max_height = 1200;
          image_quality = 60;
        };
        opener =
          {
            edit = [
              {
                run = "${config.programs.neovim.finalPackage}/bin/nvim \"$@\"";
                desc = "NeoVim";
                block = true;
                for = "unix";
              }
            ];
            /*
            The program is xdg-open's choice (xdg.mimeApps). Blocking keeps it
            a child of this terminal, which is what lets Hyprland swallow the
            terminal until the program exits. xdg-open takes a single file, so
            %s1 makes yazi run it once per selected file
            */
            open = [
              {
                run = "${xdgOpen} %s1";
                desc = "xdg-open";
                block = true;
                for = "unix";
              }
            ];
            play = [
              {
                run = "mpv \"$@\"";
                block = true;
                for = "unix";
              }
            ];
          }
          // optionalAttrs isDesktop {
            # A browser outlives the file: don't wait for it, and start it
            # outside this terminal's process tree so it can't swallow it
            browse = [
              {
                run = "${pkgs.util-linux}/bin/setsid -f ${xdgOpen} %s1";
                desc = "Browser";
                orphan = true;
                for = "linux";
              }
            ];
          }
          // optionalAttrs hasHeyComputer {
            viewer = [
              {
                run = "${lib.getExe config.programs.hey-computer.package} view --detach %s1";
                desc = "Ask Computer Viewer";
                orphan = true;
                for = "linux";
              }
            ];
          };
        /*
        Everything not listed falls through to yazi's preset, which ends in
        "open" (xdg-open). Text stays with "edit": yazi sniffs the content,
        xdg-open goes by file name first and would send e.g. *.svelte to the
        browser. Both end up in nvim inside this terminal
        */
        open.prepend_rules =
          optionals isDesktop [
            {
              url = "*.{html,htm,xhtml}";
              use = ["browse" "edit" "reveal"];
            }
          ]
          ++ [
            {
              mime = "image/*";
              use = ["open"];
            }
            {
              mime = "{audio,video}/*";
              # mpv.desktop gives music a window too, "play" stays in the terminal
              use =
                if isDesktop
                then ["open" "play"]
                else ["play" "open"];
            }
          ]
          ++ optionals hasHeyComputer [
            {
              url = "*.{md,markdown}";
              use = ["edit" "viewer"];
            }
          ]
          ++ [
            {
              mime = "text/*";
              use = ["edit"];
            }
          ];
        plugin.prepend_fetchers = [
          {
            id = "git";
            url = "*";
            run = "git";
            group = "git";
          }
          {
            id = "git";
            url = "*/";
            run = "git";
            group = "git";
          }
        ];
      };
      initLua = ./init.lua;
      flavors = {
        dark = inputs.dark-yazi;
        light = inputs.light-yazi;
      };
      theme = {
        flavor = {
          dark = "dark";
          light = "light";
        };
        status = {
          separator_open = "";
          separator_close = "";
        };
      };
      plugins =
        {
          git = pkgs.yaziPlugins.git;
          jump-to-char = pkgs.yaziPlugins.jump-to-char;
          smart-enter = pkgs.yaziPlugins.smart-enter;
          toggle-pane = pkgs.yaziPlugins.toggle-pane;
          mount = pkgs.yaziPlugins.mount;
          vcs-files = pkgs.yaziPlugins.vcs-files;
        }
        // (optionalAttrs isDarwin {
          clippy = pkgs.stdenv.mkDerivation {
            name = "yazi-clippy-plugin";
            src = pkgs.fetchFromGitHub {
              owner = "gallardo994";
              repo = "clippy.yazi";
              sha256 = "sha256-oB9DkNWvUDbSAPnxtv56frlWWYz5vtu2BJVvWH/Uags=";
              rev = "8ce55413976ebd1922dbc4fc27ced9776823df54";
            };
            installPhase = ''
              runHook preInstall
              mkdir $out
              mv main.lua $out/
              runHook postInstall
            '';
          };
        });
    };
  };
}
