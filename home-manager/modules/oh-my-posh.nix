{
  lib,
  config,
  ...
}:
with lib; let
  cfg = config.programs.configured.oh-my-posh;
in {
  options.programs.configured.oh-my-posh = {
    enable = mkEnableOption "Nice shell prompt";
  };
  config = mkIf cfg.enable {
    programs.oh-my-posh = {
      enable = true;
      enableZshIntegration = true;
      settings = {
        transient_prompt = {
          foreground = "green";
          newline = false;
          template = "❯ ";
        };
        blocks = [
          {
            type = "prompt";
            alignment = "left";
            newline = true;
            segments = [
              {
                type = "session";
                style = "plain";
                foreground = "yellow";
                template = "{{ if .SSHSession }}󰒍 <b><i>{{ .UserName }}@{{ .HostName }}</i></b> {{ end }}";
              }
              {
                type = "path";
                style = "plain";
                foreground = "blue";
                template = "<b>{{ .Path }}</b> ";
                options = {
                  style = "full";
                };
              }
              {
                type = "git";
                style = "plain";
                foreground = "green";
                template = "{{ .UpstreamIcon }} <b><i>{{ .HEAD }}</i></b>{{if .BranchStatus }} {{ .BranchStatus }}{{ end }} {{ if .Working.Changed }} {{ end }}{{ if .Staging.Changed }} {{ end }}{{ if gt .StashCount 0 }} {{ end }}";
                options = {
                  fetch_status = true;
                  fetch_push_status = true;
                  fetch_upstream_icon = true;
                  source = "cli";
                  branch_icon = "";
                  branch_identical_icon = "";
                  git_icon = "";
                  upstream_icons = {
                    "git.informatik.uni-hamburg.de" = "";
                  };
                };
              }
              {
                type = "project";
                style = "plain";
                foreground = "magenta";
                template = " {{ if .Error }}{{ .Error }}{{ else }}{{ if .Version }} {{.Version}}{{ end }}{{ end }} ";
              }
              {
                type = "nix-shell";
                style = "plain";
                foreground = "cyan";
                template = "{{ if contains .Type \"impure\" }} 󱄅 <i>devshell</i> {{ else if contains .Type \"pure\" }} 󱄅 <i>pure nix shell</i> {{ end }}";
              }
              {
                type = "status";
                style = "diamond";
                foreground = "#ffffff";
                background = "red";
                leading_diamond = "  ";
                trailing_diamond = "";
                template = "{{ if ne .Code 0 }} exited <b>{{ .Code }}</b> - <b>{{ reason .Code }}</b> {{ end }}";
              }
            ];
          }
          {
            type = "prompt";
            alignment = "right";
            segments = [
              {
                type = "argocd";
                style = "plain";
                foreground = "yellow";
                template = "  {{ .Name }}:{{ .User }}@{{ .Server }} ";
              }
              {
                type = "bun";
                style = "plain";
                foreground = "yellow";
                template = "  {{ .Full }} ";
              }
              {
                type = "docker";
                style = "plain";
                foreground = "yellow";
                template = "  {{ .Context }} ";
              }
              {
                type = "helm";
                style = "plain";
                foreground = "yellow";
                template = "  {{ .Version }} ";
              }
              {
                type = "npm";
                style = "plain";
                foreground = "yellow";
                template = "  {{ .Full }} ";
              }
              {
                type = "svelte";
                style = "plain";
                foreground = "yellow";
                template = "  {{ .Full }} ";
              }
              {
                type = "react";
                style = "plain";
                foreground = "yellow";
                template = "  {{ .Full }} ";
              }
              {
                type = "terraform";
                style = "plain";
                foreground = "yellow";
                template = "  {{.WorkspaceName}}";
              }
              {
                type = "go";
                style = "plain";
                foreground = "yellow";
                template = "  {{ .Full }} ";
              }
              {
                type = "dart";
                style = "plain";
                foreground = "yellow";
                template = "  {{ .Full }} ";
              }
              {
                type = "java";
                style = "plain";
                foreground = "yellow";
                template = "  {{ .Full }}";
              }
              {
                type = "lua";
                style = "plain";
                foreground = "yellow";
                template = "  {{ .Full }} ";
              }
              {
                type = "node";
                style = "plain";
                foreground = "yellow";
                template = "  {{ .Full }} ";
              }
              {
                type = "python";
                style = "plain";
                foreground = "yellow";
                template = "  {{ .Full }} ";
              }
              {
                type = "rust";
                style = "plain";
                foreground = "yellow";
                template = "  {{ .Full }} ";
              }
              {
                type = "zig";
                style = "plain";
                foreground = "yellow";
                template = "  {{ if .Error }}{{ .Error }}{{ else }}{{ .Full }}{{ end }} ";
              }
              # {
              #   type = "spotify";
              #   style = "plain";
              #   foreground = "green";
              #   include_folders = [
              #     (
              #       if isDarwin
              #       then "/Users/${systemArgs.username}"
              #       else "/home/${systemArgs.username}"
              #     )
              #   ];
              #   template = "{{ if eq .Status \"playing\" }} 󰓇 {{ .Artist }} - {{ .Track }}{{ end }}";
              # }
              {
                type = "os";
                style = "plain";
                foreground = "default";
                template = "  {{.Icon}} ";
              }
            ];
          }
          {
            type = "prompt";
            alignment = "left";
            newline = true;
            segments = [
              {
                type = "vimode";
                style = "plain";
                foreground = "green";
                template = "{{ if eq .Mode \"normal\" }}❮ {{ else }}❯ {{ end }}";
              }
            ];
          }
        ];

        tooltips_action = "extend";
        tooltips = [
          {
            type = "executiontime";
            tips = [
              "t"
              "time"
            ];
            style = "diamond";
            foreground = "#ffffff";
            background = "#C15B00";
            leading_diamond = "  ";
            trailing_diamond = "";
            template = " ran for <b>{{ .FormattedMs }}</b> ";
            options = {
              threshold = 0;
              style = "round";
            };
          }
        ];

        shell_integration = true;
        # Cursor row 1 detection is handled in Zsh hooks below without \e[6n] / stty
        # so immediate input after spawning a terminal is never swallowed or lagged.
        enable_cursor_positioning = false;
        async = true;
        streaming = 60;
        version = 4;
      };
    };

    programs.zsh.initContent = mkIf config.programs.zsh.enable (mkOrder 1200 ''
      # Track whether the prompt sits at row 1 (fresh TTY, `clear`/`reset`, or Ctrl+L)
      # and export POSH_CURSOR_LINE for oh-my-posh without blocking on \e[6n] / stty.
      zmodload -F zsh/stat b:zstat 2>/dev/null
      zmodload zsh/datetime 2>/dev/null

      _omp_cursor_at_top=0
      () {
        local -a stat
        if [[ -z ''${_OMP_TTY:-} || $_OMP_TTY != $TTY ]] &&
          zstat -A stat +ctime -- "$TTY" 2>/dev/null &&
          (( EPOCHREALTIME - stat[1] < 5 )); then
          _omp_cursor_at_top=1
        fi
      }
      typeset -gx _OMP_TTY=$TTY
      _omp_cursor_last_cmd=""

      _omp_cursor_preexec() {
        _omp_cursor_last_cmd=$2
      }

      _omp_cursor_precmd() {
        local last_status=$?
        emulate -L zsh -o extendedglob

        if (( _omp_cursor_at_top )); then
          _omp_cursor_at_top=0
          export POSH_CURSOR_LINE=1
        elif (( last_status == 0 )) &&
          [[ $_omp_cursor_last_cmd == [[:space:]]#(command[[:space:]]##)#(clear([[:space:]]##(-x|-T[[:space:]]#[[:graph:]]#))#|reset)[[:space:]]# ]]; then
          export POSH_CURSOR_LINE=1
        else
          export POSH_CURSOR_LINE=2
        fi
        _omp_cursor_last_cmd=""
      }

      autoload -Uz add-zsh-hook
      add-zsh-hook preexec _omp_cursor_preexec
      precmd_functions=(_omp_cursor_precmd ''${precmd_functions[@]:#_omp_cursor_precmd})

      _omp_clear_screen() {
        export POSH_CURSOR_LINE=1
        (( $+functions[_omp_cleanup_stream] )) && _omp_cleanup_stream
        (( $+functions[_omp_serve_abort] )) && _omp_serve_abort
        if (( $+functions[_omp_get_prompt] )); then
          eval "$(_omp_get_prompt primary --eval)"
        fi
        zle .clear-screen
      }
      zle -N clear-screen _omp_clear_screen
    '');
  };
}
