{
  host,
  lib,
  config,
  inputs,
  pkgs,
  ...
}:
with lib; let
  cfg = config.programs.configured.yazi;
  inherit (host) isDarwin isDesktop;
  hasHeyComputer = config.programs.configured.hey-computer.enable;
  hcCopy =
    (import ../../scriptLib.nix {
      inherit pkgs;
      config = {};
    }).heyComputerCopy;
  hasHeyComputerContext = (!isDarwin) && hasHeyComputer;
  xdgOpen = "${pkgs.xdg-utils}/bin/xdg-open";
  wlCopyFilesPlugin = pkgs.writeTextDir "main.lua" (
    builtins.replaceStrings
    ["@wlCopyFiles@"]
    ["${pkgs.wl-copy-files}/bin/wl-copy-files"]
    (builtins.readFile ./plugins/wl-copy-files/main.lua)
  );
  hcContextPlugin = pkgs.writeTextDir "main.lua" ''
    local snapshot = ya.sync(function()
      local tab = cx.active
      local cwd = tostring(tab.current.cwd)
      local sel = {}
      for _, u in pairs(tab.selected) do
        sel[#sel + 1] = tostring(u.url)
      end
      table.sort(sel)
      local h = tab.current.hovered
      return ya.json_encode({
        cwd = cwd,
        selected = sel,
        hovered = h and tostring(h.url) or "",
        hovered_is_dir = h and h.cha.is_dir or false,
      })
    end)

    return {
      entry = function(_, job)
        local arg1 = job.args and job.args[1] or ""
        if arg1 == "register" then
          Command("sh"):arg({
            "-c",
            'dir="''${XDG_RUNTIME_DIR:-/tmp}/hey-computer-yazi"; mkdir -p -m 700 "$dir" && umask 077 && printf "%s" "$YAZI_ID" > "$dir/$PPID"',
          }):status()
          return
        end
        if arg1:sub(1, 1) ~= "/" then
          return
        end
        ya.emit("escape", { visual = true })
        ya.sleep(0.01)
        local data = snapshot()
        local f = io.open(arg1, "w")
        if f then
          f:write(data .. "\n")
          f:close()
        end
      end,
    }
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
              run =
                if isDesktop
                then "plugin term-file-chooser smart-l"
                else "plugin smart-enter";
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
          ++ (optionals isDesktop [
            {
              on = "<C-s>";
              run = "plugin term-file-chooser save";
              desc = "Save file / confirm directory in portal chooser";
            }
            {
              on = "<Enter>";
              run = "plugin term-file-chooser enter";
              desc = "Open / enter or save in portal chooser";
            }
            {
              on = "Y";
              run = ["escape --visual" "yank" "plugin wl-copy-files"];
              desc = "Yank to System Clipboard";
            }
          ])
          ++ (optionals isDarwin [
            {
              on = "Y";
              run = ["yank" "plugin clippy"];
              desc = "Yank to System Clipboard";
            }
          ]);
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
                desc = hcCopy.app;
                orphan = true;
                for = "unix";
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
      initLua = concatStringsSep "\n" (
        [(builtins.readFile ./init.lua)]
        ++ optional hasHeyComputerContext ''
          ya.emit("plugin", { "hc-context", "register" })
        ''
        ++ optional isDesktop ''
          require("term-file-chooser"):setup()
        ''
      );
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
        // (optionalAttrs hasHeyComputerContext {
          hc-context = hcContextPlugin;
        })
        // (optionalAttrs isDesktop {
          term-file-chooser = ./plugins/term-file-chooser;
          wl-copy-files = wlCopyFilesPlugin;
        })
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
