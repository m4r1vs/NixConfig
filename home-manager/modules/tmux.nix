{
  host,
  lib,
  config,
  pkgs,
  scripts,
  ...
}:
with lib; let
  cfg = config.programs.configured.tmux;
  inherit (host) isDarwin isWSL;
  hasHeyComputer = config.programs.configured.hey-computer.enable;
  hcCopy =
    (import ../scriptLib.nix {
      inherit pkgs;
      config = {};
    }).heyComputerCopy;
  heyComputer = lib.getExe config.programs.hey-computer.package;
  tmuxAskPane = pkgs.writeShellScript "tmux-ask-pane" ''
    set -euo pipefail

    pane_id="''${1:-}"
    target_args=()
    if [ -n "$pane_id" ]; then
      target_args=(-t "$pane_id")
    fi

    ${
      if isDarwin
      then ''
        base_dir="''${XDG_RUNTIME_DIR:-''${TMPDIR:-/tmp}}"
        snap_dir="''${base_dir%/}/hey-computer-tmux-$(${pkgs.coreutils}/bin/id -u)"
      ''
      else ''
        snap_dir="''${XDG_RUNTIME_DIR:-/tmp}/hey-computer-tmux"
      ''
    }
    ${pkgs.coreutils}/bin/mkdir -p -m 700 "$snap_dir"
    tmp=$(${pkgs.coreutils}/bin/mktemp "$snap_dir/pane-XXXXXX.txt")
    ${pkgs.coreutils}/bin/chmod 600 "$tmp"
    trap '${pkgs.coreutils}/bin/rm -f "$tmp"' EXIT

    meta=$(${pkgs.tmux}/bin/tmux display-message "''${target_args[@]}" -p '# tmux pane #{session_name}:#{window_index}.#{pane_index} (#{pane_current_command} — #{pane_current_path})' 2>/dev/null || printf '# tmux pane snapshot')
    captured=$(${pkgs.tmux}/bin/tmux capture-pane "''${target_args[@]}" -p -S -150 2>/dev/null || true)
    trimmed=$(printf '%s\n' "$captured" | ${pkgs.gnused}/bin/sed -e :a -e '/^[[:space:]]*$/{$d;N;ba' -e '}')
    if [ -z "$trimmed" ]; then
      trimmed="(pane is currently blank)"
    fi
    printf '%s\n\n%s\n' "$meta" "$trimmed" > "$tmp"

    ${lib.optionalString (!isDarwin) ''
      runtime_dir="''${XDG_RUNTIME_DIR:-/tmp}"
      if [ -z "''${WAYLAND_DISPLAY:-}" ] || [ ! -S "$runtime_dir/$WAYLAND_DISPLAY" ]; then
        for sock in "$runtime_dir"/wayland-*; do
          if [ -S "$sock" ]; then
            export WAYLAND_DISPLAY="''${sock##*/}"
            break
          fi
        done
      fi
    ''}

    ${
      if isDarwin
      then ''
        ${lib.getExe config.programs.hey-computer.viewer.package} --ask --attach "$tmp" --placeholder "${hcCopy.ask} about tmux pane…"
      ''
      else ''
        HEY_COMPUTER_ATTACH_FILE="''${tmp}"$'\n' \
          HEY_COMPUTER_PROMPT_PREFIX="${hcCopy.ask} about tmux pane…" \
          ${scripts.menu} --wait ask || {
            # 1: closed without asking. tmux shows any code but 0 over the pane
            rc=$?
            [ "$rc" -eq 1 ] || exit "$rc"
          }
      ''
    }
  '';
  tmuxHandbackPane = pkgs.writeShellScript "tmux-handback-pane" ''
    set -euo pipefail

    pane_id="''${1:-}"
    if [ -z "$pane_id" ]; then
      pane_id=$(${pkgs.tmux}/bin/tmux display-message -p '#{pane_id}' 2>/dev/null || true)
    fi
    if [ -z "$pane_id" ]; then
      ${pkgs.tmux}/bin/tmux display-message "${hcCopy.app}: could not determine active tmux pane" 2>/dev/null || true
      exit 0
    fi

    ${lib.optionalString (!isDarwin) ''
      runtime_dir="''${XDG_RUNTIME_DIR:-/tmp}"
      if [ -z "''${WAYLAND_DISPLAY:-}" ] || [ ! -S "$runtime_dir/$WAYLAND_DISPLAY" ]; then
        for sock in "$runtime_dir"/wayland-*; do
          if [ -S "$sock" ]; then
            export WAYLAND_DISPLAY="''${sock##*/}"
            break
          fi
        done
      fi
    ''}

    if output=$(${heyComputer} coding handback --pane "$pane_id" 2>&1); then
      first_line="''${output%%$'\n'*}"
      first_line="''${first_line//$'\r'/}"
      if [ -n "$first_line" ]; then
        ${pkgs.tmux}/bin/tmux display-message "${hcCopy.app}: handed back ($first_line)" 2>/dev/null || true
      else
        ${pkgs.tmux}/bin/tmux display-message "${hcCopy.app}: handed pane $pane_id back to ${hcCopy.ai}" 2>/dev/null || true
      fi
    else
      err_line=""
      while IFS= read -r line; do
        line="''${line//$'\r'/}"
        line="''${line#"''${line%%[![:space:]]*}"}"
        if [ -n "$line" ]; then
          err_line="$line"
          break
        fi
      done <<<"$output"

      if [[ "$output" == *"could not resolve managed coding session id"* ]]; then
        ${pkgs.tmux}/bin/tmux display-message "${hcCopy.app}: pane $pane_id is not a handed-off coding session" 2>/dev/null || true
      elif [ -n "$err_line" ]; then
        ${pkgs.tmux}/bin/tmux display-message "${hcCopy.app}: handback failed: $err_line" 2>/dev/null || true
      else
        ${pkgs.tmux}/bin/tmux display-message "${hcCopy.app}: pane $pane_id is not a handed-off coding session" 2>/dev/null || true
      fi
    fi
  '';
  mkTmuxWindowStatusFormat = {
    shellIconMap,
    showPaneCount,
  }: let
    iconSubstitutions = lib.concatStrings (lib.mapAttrsToList
      (cmd: icon: "#{s|${cmd}|${icon}|:")
      shellIconMap);

    closeSubstitutions = lib.concatStrings (
      lib.replicate
      (lib.length (lib.attrNames shellIconMap))
      "}"
    );

    pathFormat = "#{s|${config.home.username}|~|:#{b:pane_current_path}}";

    format =
      "#{?#{==:#{pane_current_command},zsh},"
      + "#{?#{window_active},,} ${pathFormat},"
      + "${"${iconSubstitutions}#{pane_current_command}${closeSubstitutions}"}"
      # Claude Code sets the pane title to "✳ <session name>" (follows /rename);
      # show that name instead of the directory, without the prefix glyph.
      + " #{?#{m/r:claude,#{pane_current_command}},#{s|^[^ ]+ ||:pane_title},${pathFormat}}"
      + "}${
        if showPaneCount
        then "#{?#{>:#{window_panes},1}, (#{window_panes}),}"
        else ""
      }";
  in
    format;
in {
  options.programs.configured.tmux = {
    enable = mkEnableOption "Terminal Multiplexer";
    shellIconMap = mkOption {
      type = types.attrsOf types.str;
      default = {
        ".claude-wrapped" = "";
        ".-wrapped" = "";
        ".opencode-wrapp" = "";
        "\," = "󰸣";
        "python.*" = "󰌠";
        agy = "󱜙";
        bash = "";
        bun = "";
        caffeinate = "";
        cargo = "";
        claude = "";
        docker = "󰡨";
        ghostty = "󰊠";
        git = "";
        golazo = "󰒸";
        htop = "";
        hunk = "";
        journalctl = "";
        k9s = "󰠳";
        lazygit = "";
        mpv = "";
        newsboat = "󰎕";
        nix = "󱄅";
        node = "";
        nvim = "";
        opencode = "";
        postgres = "";
        rustc = "";
        rustup = "";
        scp = "󰡰";
        spotify_player = "";
        ssh = "󰒍";
        sudo =
          if isDarwin
          then "  root"
          else "";
        terraform = "";
        tmux = ""; # on macos zsh is not always immediately loaded
        yazi = "󰇥";
      };
      description = "Map program-names to their icons";
    };
    showPaneCount = mkOption {
      type = types.bool;
      default = true;
      description = "Whether to show number of open panes (if more than 1)";
    };
  };
  config = mkIf cfg.enable {
    programs.tmux = {
      enable = true;
      package = pkgs.tmux;
      keyMode = "vi";
      shortcut = "Space";
      escapeTime = 0;
      baseIndex = 1;
      disableConfirmationPrompt = true;
      sensibleOnTop = true;
      mouse = true;
      historyLimit = 5000;
      terminal = "xterm-256color";
      extraConfig =
        /*
        tmux
        */
        ''
          set -g allow-passthrough all
          set -g focus-events on
          set -s extended-keys always
          set -s extended-keys-format csi-u
          set -as terminal-features 'xterm*:extkeys'
          ${lib.optionalString isWSL ''
            set -s copy-command '${pkgs.win32yank}/bin/win32yank.exe -i --crlf'
          ''}
          set -ga update-environment TERM
          set -ga update-environment TERM_PROGRAM
          ${lib.optionalString (!isDarwin) ''
            set -ga update-environment WAYLAND_DISPLAY
            set -ga update-environment HYPRLAND_INSTANCE_SIGNATURE
          ''}

          # update-environment only applies when a client attaches, so a session kept
          # the SSH_CONNECTION of an SSH client that left while a local one stayed.
          # Switching a client to its own session applies it again. run-shell -C
          # because set-hook commands do not expand formats in -c and -t. The switch also
          # leaves the prefix table, which has to survive if the prefix triggered this.
          set-hook -g client-active 'run-shell -C "switch-client -c \"#{hook_client}\" -t \"=#{client_session}\" #{?client_prefix,; switch-client -c \"#{hook_client}\" -T prefix,}"'

          # Theme all tmux UI elements from the wallpaper palette (@minimal-tmux-bg = primary,
          # @secondary-color = secondary) sourced from ~/.theme/tmux/colors.conf.
          set -g pane-border-style "fg=brightblack"
          set -g pane-active-border-style "fg=#{?#{||:#{pane_modal_flag},#{||:#{pane_marked},#{||:#{synchronize-panes},#{pane_in_mode}}}},#{@minimal-tmux-bg},#{@secondary-color}}"
          set -g popup-style "fg=default,bg=default"
          set -gF popup-border-style "fg=#{@secondary-color},bg=default"
          set -g menu-style "fg=default,bg=default"
          set -gF menu-selected-style "bg=#{@minimal-tmux-bg},fg=#000000"
          set -gF menu-border-style "fg=#{@secondary-color},bg=default"
          set -gF tree-mode-border-style "fg=#{@secondary-color},bg=default"
          set -g tree-mode-preview-style "fg=#{?#{||:#{&&:#{pane_format},#{pane_active}},#{&&:#{window_format},#{window_active}}},#{@minimal-tmux-bg},#{@secondary-color}}"
          set -gF display-panes-border-style "fg=#{@secondary-color},bg=default"
          set -gF display-panes-active-colour "#{@minimal-tmux-bg}"
          set -gF display-panes-colour "#{@secondary-color}"
          set -gF clock-mode-colour "#{@minimal-tmux-bg}"
          set -gF pane-scrollbars-style "bg=default,fg=#{@secondary-color},width=1,pad=0"
          set -gF mode-style "noattr,bg=#{@minimal-tmux-bg},fg=#000000"
          set -g message-style "bg=#{@minimal-tmux-bg},fg=#000000,#{?#{m/r:(^|#,)IS(PANE|MODE)($|#,),#{prompt_flags}},,fill=#{@minimal-tmux-bg}}"
          set -g message-command-style "bg=default,fg=#{@secondary-color},#{?#{m/r:(^|#,)IS(PANE|MODE)($|#,),#{prompt_flags}},,fill=default}"
          set -gF copy-mode-match-style "bg=#{@secondary-color},fg=#000000"
          set -gF copy-mode-current-match-style "bg=#{@minimal-tmux-bg},fg=#000000"
          set -gF copy-mode-mark-style "bg=#{@secondary-color},fg=#000000"
          set -gF copy-mode-current-line-number-style "fg=#{@secondary-color}"
          set -gF switch-mode-match-style "bg=#{@secondary-color},fg=#000000"
          set -gF window-status-activity-style "fg=#{@secondary-color}"
          set -gF window-status-bell-style "fg=#{@minimal-tmux-bg},bold"
          set -g @jump-bg-color '\e[0m\e[90m'

          set -gu default-command
          set -g default-shell "$SHELL"

          set-option -g set-titles on
          set-option -g set-titles-string "${mkTmuxWindowStatusFormat {
            inherit (cfg) shellIconMap;
            inherit (cfg) showPaneCount;
          }}"

          bind-key -n M-L switch-client -n
          bind-key -n M-S-l switch-client -n
          bind-key -n M-S-L switch-client -n
          bind-key -n M-H switch-client -p
          bind-key -n M-S-h switch-client -p
          bind-key -n M-S-H switch-client -p
          bind-key -n M-N new-session
          bind-key -n M-S-n new-session
          bind-key -n M-S-N new-session
          bind-key -n M-X run-shell 'if [ "$(tmux list-sessions | wc -l)" -eq 1 ]; then tmux new-session -d; fi; tmux switch-client -n; tmux kill-session -t "#S"'
          bind-key -n M-S-x run-shell 'if [ "$(tmux list-sessions | wc -l)" -eq 1 ]; then tmux new-session -d; fi; tmux switch-client -n; tmux kill-session -t "#S"'
          bind-key -n M-S-X run-shell 'if [ "$(tmux list-sessions | wc -l)" -eq 1 ]; then tmux new-session -d; fi; tmux switch-client -n; tmux kill-session -t "#S"'

          bind-key C-e copy-mode \; if-shell -F "#{pane_in_mode}" "send-keys C-e" "copy-mode \; send-keys C-e"
          bind-key C-y copy-mode \; if-shell -F "#{pane_in_mode}" "send-keys C-y" "copy-mode \; send-keys C-y"
          bind-key C-u copy-mode \; if-shell -F "#{pane_in_mode}" "send-keys C-u" "copy-mode \; send-keys C-u"
          bind-key C-d copy-mode \; if-shell -F "#{pane_in_mode}" "send-keys C-d" "copy-mode \; send-keys C-d"

          bind-key -T copy-mode-vi v send-keys -X begin-selection
          bind-key -T copy-mode-vi C-v send-keys -X rectangle-toggle
          ${lib.optionalString (!isWSL) ''
            bind-key -T copy-mode-vi y send-keys -X copy-selection-and-cancel
          ''}
          bind-key v copy-mode
          bind-key k copy-mode

          bind-key n run-shell 'current_session=$(tmux display-message -p "#S"); sessions=$(tmux list-sessions -F "#S"); num_sessions=$(echo "$sessions" | wc -l); if [ "$num_sessions" -eq 1 ]; then new_session=$(tmux new-session -d -P -F "#S"); tmux move-window -t "$new_session:"; tmux switch-client -t "$new_session"; else next_session=$(echo "$sessions" | awk -v curr="$current_session" "{ s[NR] = \$1; if (\$1 == curr) idx = NR } END { next_idx = (idx % NR) + 1; print s[next_idx] }"); tmux move-window -t "$next_session:"; tmux switch-client -t "$next_session"; fi'
          bind-key p run-shell 'current_session=$(tmux display-message -p "#S"); sessions=$(tmux list-sessions -F "#S"); num_sessions=$(echo "$sessions" | wc -l); if [ "$num_sessions" -eq 1 ]; then new_session=$(tmux new-session -d -P -F "#S"); tmux move-window -t "$new_session:"; tmux switch-client -t "$new_session"; else prev_session=$(echo "$sessions" | awk -v curr="$current_session" "{ s[NR] = \$1; if (\$1 == curr) idx = NR } END { prev_idx = (idx - 2 + NR) % NR + 1; print s[prev_idx] }"); tmux move-window -t "$prev_session:"; tmux switch-client -t "$prev_session"; fi'

          # Window bindings
          bind-key -n M-l next
          bind-key -n M-h prev
          bind-key -n M-n new-window -c "#{pane_current_path}" \;
          ${lib.optionalString config.programs.configured.claude-code.enable ''
            bind-key -n M-i new-window -c "#{pane_current_path}" ${config.programs.claude-code.finalPackage}/bin/claude \; split-window -h -p 65 -c "#{pane_current_path}" ${lib.getExe config.programs.neovim.finalPackage} \; split-window -v -p 12 -c "#{pane_current_path}"
          ''}
          bind-key -n M-x kill-window
          bind-key -n M-1 select-window -t 1
          bind-key -n M-2 select-window -t 2
          bind-key -n M-3 select-window -t 3
          bind-key -n M-4 select-window -t 4
          bind-key -n M-5 select-window -t 5
          bind-key -n M-6 select-window -t 6
          bind-key -n M-7 select-window -t 7
          bind-key -n M-8 select-window -t 8
          bind-key -n M-9 select-window -t 9
          bind-key -n M-0 select-window -t 10

          # Toggle Status bar
          bind-key z set status

          bind-key l swap-window -t +1 \; next
          bind-key h swap-window -t -1 \; prev

          # Pane splits
          bind-key -n M-v split-window -h -c "#{pane_current_path}"
          bind-key -n M-s split-window -v -c "#{pane_current_path}"
          bind-key -n M-u break-pane

          # Navigation
          bind-key -n C-h if -F "#{@pane-is-vim}" 'send-keys C-h'  'select-pane -L'
          bind-key -n C-j if -F "#{@pane-is-vim}" 'send-keys C-j'  'select-pane -D'
          bind-key -n C-k if -F "#{@pane-is-vim}" 'send-keys C-k'  'select-pane -U'
          bind-key -n C-l if -F "#{@pane-is-vim}" 'send-keys C-l'  'select-pane -R'

          # Smart pane resizing with awareness of Neovim splits.
          bind-key -n C-M-h if -F "#{@pane-is-vim}" 'send-keys C-M-h' 'resize-pane -L 6'
          bind-key -n C-M-j if -F "#{@pane-is-vim}" 'send-keys C-M-j' 'resize-pane -D 6'
          bind-key -n C-M-k if -F "#{@pane-is-vim}" 'send-keys C-M-k' 'resize-pane -U 6'
          bind-key -n C-M-l if -F "#{@pane-is-vim}" 'send-keys C-M-l' 'resize-pane -R 6'
          bind-key -r -N "Resize the pane down by 5" J resize-pane -D 5
          bind-key -r -N "Resize the pane up by 5" K resize-pane -U 5
          bind-key -r -N "Resize the pane right by 5" L resize-pane -R 5

          # Navigation in Copy mode
          bind-key -T copy-mode-vi 'C-h' select-pane -L
          bind-key -T copy-mode-vi 'C-j' select-pane -D
          bind-key -T copy-mode-vi 'C-k' select-pane -U
          bind-key -T copy-mode-vi 'C-l' select-pane -R
          bind-key -T copy-mode-vi 'C-\' select-pane -l

          # Maximize Pane
          bind-key -n M-f resize-pane -Z \;

          # dont ask for confirmation closing panes
          bind-key x kill-pane
          bind-key Enter split-window
          ${
            if hasHeyComputer
            then ''
              bind-key a run-shell -b '${tmuxAskPane} "#{pane_id}"'
              bind-key H run-shell -b "${tmuxHandbackPane} '#{pane_id}'"
            ''
            else ''
              bind-key -r -N "Resize the pane left by 5" H resize-pane -L 5
            ''
          }

          # If getting strings cut in left status or right
          # Here 20 is the length of the characters in the string
          set -g status-right-length 60
          set -g status-left-length 60

          # Nothing in the status line forks anymore; hooks below handle changes
          set -g status-interval 30

          # Update status bar immediately on session/window changes
          set-hook -g client-session-changed 'refresh-client -S'
          set-hook -g session-window-changed 'refresh-client -S'
          set-hook -g window-pane-changed    'refresh-client -S'
          set-hook -g after-new-window       'refresh-client -S'
          set-hook -g after-new-session      'refresh-client -S'
          set-hook -g session-closed         'refresh-client -S'
          set-hook -g client-attached        'refresh-client -S'
          set-hook -g client-detached        'refresh-client -S'
          set-hook -g session-renamed        'refresh-client -S'
          set-hook -g window-linked          'refresh-client -S'
          set-hook -g window-unlinked        'refresh-client -S'
        '';
      plugins = with pkgs.tmuxPlugins;
      # tmux-jump pulls ruby (~41 MiB); only install on dev hosts
        lib.optionals host.isDev [jump]
        ++ [
          {
            plugin = yank;
            extraConfig = lib.optionalString isWSL ''
              set -g @override_copy_command '${pkgs.win32yank}/bin/win32yank.exe -i --crlf'
            '';
          }
          {
            plugin = minimal-tmux-status;
            extraConfig = ''
              set -g @minimal-tmux-fg "#000000"
              set -g @minimal-tmux-justify "centre"
              set -g @minimal-tmux-indicator-str ""
              set -g @minimal-tmux-indicator true
              set -g @minimal-tmux-status "bottom"
              # tmux 3.8 changed window-status-current-style default to underscore,
              # which minimal-tmux-status does not override.
              set -g window-status-current-style default

              source-file ~/.theme/tmux/colors.conf

              # Enables or disables the left and right status bar
              set -g @minimal-tmux-right true
              set -g @minimal-tmux-left true

              # expanded icon (fullscreen icon)
              set -g @minimal-tmux-expanded-icon " "

              # on all tabs (default is false)
              # false will make it visible for the current tab only
              set -g @minimal-tmux-show-expanded-icons-for-all-tabs false

              # To add or remove extra text in status bar
              set -g @minimal-tmux-status-right-extra ""
              set -g @minimal-tmux-status-left-extra "       "

              # To make the selection box rounded () or edged <>
              set -g @minimal-tmux-use-arrow false

              set -g @minimal-tmux-window-status-format " ${mkTmuxWindowStatusFormat {
                inherit (cfg) shellIconMap;
                inherit (cfg) showPaneCount;
              }} "

              # Not recommended to change these values
              set -g @minimal-tmux-status-right "                                             %d.%m. 󰥔 %H:%M"
              # #{S/n:...} loops over sessions (sorted by name, like tmux ls) natively, so the status bar no longer
              # forks `sh | tmux ls | tr` on every refresh. Trailing spaces pad like the old printf.
              set -g @minimal-tmux-status-left "#{S/n:#{?session_attached,#[fg=#{@secondary-color}],#[fg=#826F62]} ${mkTmuxWindowStatusFormat {
                inherit (cfg) shellIconMap;
                showPaneCount = false;
              }} (#{session_windows}) #[fg=default]}${lib.fixedWidthString 60 " " ""}"
            '';
          }
        ];
    };
  };
}
