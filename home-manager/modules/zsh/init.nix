{
  lib,
  pkgs,
  hasHeyComputer ? false,
  heyComputer ? null,
}: let
  # Generated at build time instead of running `fzf --zsh` in every shell
  fzfInit = pkgs.runCommand "fzf-init.zsh" {} "${lib.getExe pkgs.fzf} --zsh > $out";
in
  # bash
  ''
    export MANPAGER="${lib.getExe pkgs.bat} -plman"
    help() {
        "$@" --help 2>&1 | ${lib.getExe pkgs.bat} --plain --language=help
    }

    export _ZO_FZF_OPTS="--tmux 80%,80% --bind ctrl-e:preview-down,ctrl-y:preview-up,alt-k:up,alt-j:down --preview \"FILE=\"{}\"; FILE=\"\$(echo \"\$FILE\" | sed \"s/\'//g\")\"; ${pkgs.lsd}/bin/lsd --git --icon=always --color=always --tree --depth=2 /\"\''${FILE#*/}\"\""
    zvm_after_init_commands+=("source ${fzfInit}")

    zstyle ':fzf-tab:*' use-fzf-default-opts yes

    zoxide_jump() {
      if zi; then
        zle push-line
        zle accept-line
      fi
      zle redisplay
    }
    zle -N zoxide_jump
    bindkey -M 'viins' '^Z' zoxide_jump

    bindkey -M 'viins' '^[m' up-line-or-beginning-search
    bindkey -M 'vicmd' '^[m' up-line-or-beginning-search
  ''
  + lib.optionalString hasHeyComputer ''

    # Ask Computer shell helpers (ask / ?? / wtf / @) & Alt+a command generator
    : ''${_HC_BIN:=${heyComputer}}

    _hc_runtime_dir() {
      local dir="''${XDG_RUNTIME_DIR:-/tmp}/hey-computer-zsh"
      ${pkgs.coreutils}/bin/mkdir -p -m 700 "$dir"
      print -r -- "$dir"
    }

    # Reads piped stdin into $1 (an existing 0600 temp file), capping at ~500 KiB
    # (head + tail preserved). Returns 0 when non-empty, 1 when stdin was empty.
    _hc_capture_stdin() {
      emulate -L zsh
      local dest="$1" dir raw size head_bytes=102400 tail_bytes=409600 dropped
      dir="''${dest:h}"
      raw="$(${pkgs.coreutils}/bin/mktemp "$dir/raw-XXXXXX.txt")" || return 2
      ${pkgs.coreutils}/bin/chmod 600 "$raw"
      {
        ${pkgs.coreutils}/bin/cat > "$raw"
        size="$(${pkgs.coreutils}/bin/wc -c < "$raw")"
        size="''${size//[[:space:]]/}"
        if (( size == 0 )); then
          return 1
        fi
        if (( size > 512000 )); then
          dropped=$(( size - head_bytes - tail_bytes ))
          {
            ${pkgs.coreutils}/bin/head -c "$head_bytes" -- "$raw"
            printf '\n... [truncated %d bytes of %d-byte piped stdin] ...\n' "$dropped" "$size"
            ${pkgs.coreutils}/bin/tail -c "$tail_bytes" -- "$raw"
          } > "$dest"
          print -u2 -- "hey-computer: piped stdin ($size bytes) truncated to ~500 KiB (kept head + tail)"
        else
          ${pkgs.coreutils}/bin/mv -f -- "$raw" "$dest"
          raw=""
        fi
        return 0
      } always {
        [[ -n "$raw" ]] && ${pkgs.coreutils}/bin/rm -f -- "$raw"
      }
    }

    _hc_strip_cmd() {
      emulate -L zsh
      setopt extendedglob
      local s="$1"
      local -a lines
      lines=("''${(@ps:\n:)s}")
      while (( $#lines > 0 )) && [[ "''${lines[1]}" == [[:space:]]# ]]; do
        lines=("''${lines[@]:1}")
      done
      while (( $#lines > 0 )) && [[ "''${lines[-1]}" == [[:space:]]# ]]; do
        lines=("''${lines[@]:0:-1}")
      done
      if (( $#lines >= 2 )) && [[ "''${lines[1]}" == [[:space:]]#\`\`\`* ]] && [[ "''${lines[-1]}" == [[:space:]]#\`\`\`[[:space:]]# ]]; then
        lines=("''${lines[@]:1:-1}")
        while (( $#lines > 0 )) && [[ "''${lines[1]}" == [[:space:]]# ]]; do
          lines=("''${lines[@]:1}")
        done
        while (( $#lines > 0 )) && [[ "''${lines[-1]}" == [[:space:]]# ]]; do
          lines=("''${lines[@]:0:-1}")
        done
      fi
      s="''${(F)lines}"
      if [[ "$s" == \`*\` ]]; then
        local inner="''${s#\`}"
        inner="''${inner%\`}"
        if [[ "$inner" != *\`* ]]; then
          s="$inner"
        fi
      fi
      if [[ "$s" == '$ '* ]]; then
        s="''${s#'$ '}"
      elif [[ "$s" == '❯ '* ]]; then
        s="''${s#'❯ '}"
      fi
      REPLY="$s"
    }

    # Generates a runnable zsh command into REPLY (sets _HC_GEN_ERR on failure).
    _hc_gen_cmd() {
      emulate -L zsh
      local request="$1" attach="''${2:-}" prompt out dir err_file rc
      local -a hc_args
      request="''${request#"''${request%%[![:space:]]*}"}"
      if [[ "$request" == '#'* ]]; then
        request="''${request#\#}"
        request="''${request#"''${request%%[![:space:]]*}"}"
      fi
      prompt="Convert the following request into a single runnable zsh command for directory ''${PWD} (Linux/NixOS).
    Output ONLY the raw runnable zsh command — no explanation, no prose, no markdown code fences, and no leading '\$ ' prompt.
    Do NOT execute the command, run tools, or modify any files; only return the exact command text for the user to review.

    Request: ''${request}"

      hc_args=(ask --profile fast --new --print --source cli)
      [[ -n "$attach" ]] && hc_args+=(-f "$attach")
      hc_args+=(-- "$prompt")

      dir="$(_hc_runtime_dir)" || { _HC_GEN_ERR="cannot create runtime dir"; return 1; }
      err_file="$(${pkgs.coreutils}/bin/mktemp "$dir/gen-err-XXXXXX.txt")" || { _HC_GEN_ERR="mktemp failed"; return 1; }
      ${pkgs.coreutils}/bin/chmod 600 "$err_file"
      {
        out="$("$_HC_BIN" "''${hc_args[@]}" </dev/null 2>"$err_file")"
        rc=$?
        if (( rc != 0 )); then
          _HC_GEN_ERR="$(${pkgs.coreutils}/bin/head -n 1 -- "$err_file" 2>/dev/null)"
          [[ -z "$_HC_GEN_ERR" ]] && _HC_GEN_ERR="exit status $rc"
          REPLY=""
          return $rc
        fi
      } always {
        ${pkgs.coreutils}/bin/rm -f -- "$err_file"
      }

      _hc_strip_cmd "$out"
      if [[ -z "$REPLY" ]]; then
        _HC_GEN_ERR="empty response"
        return 1
      fi
      _HC_GEN_ERR=""
      return 0
    }

    _hc_ask() {
      emulate -L zsh
      local use_print=1 is_bg=0 has_files=0 has_stdin=0
      local -a hc_args prompt_words
      local dir tmp=""

      while (( $# > 0 )); do
        case "$1" in
          --print)
            use_print=1
            shift
            ;;
          --ui|--view|--toast|--no-print)
            use_print=0
            shift
            ;;
          -b|--background)
            is_bg=1
            use_print=0
            hc_args+=(-b)
            shift
            ;;
          --new)
            hc_args+=(--new)
            shift
            ;;
          -p|--profile|--reply-to)
            if (( $# < 2 )); then
              print -u2 -- "ask: option $1 requires an argument"
              return 2
            fi
            hc_args+=("$1" "$2")
            shift 2
            ;;
          --profile=*|--reply-to=*)
            hc_args+=("$1")
            shift
            ;;
          -f|--file|-i|--image)
            if (( $# < 2 )); then
              print -u2 -- "ask: option $1 requires an argument"
              return 2
            fi
            has_files=1
            hc_args+=("$1" "$2")
            shift 2
            ;;
          --file=*|--image=*)
            has_files=1
            hc_args+=("$1")
            shift
            ;;
          --)
            shift
            prompt_words+=("$@")
            break
            ;;
          *)
            prompt_words+=("$@")
            break
            ;;
        esac
      done

      if [[ ! -t 0 ]]; then
        dir="$(_hc_runtime_dir)" || return 1
        tmp="$(${pkgs.coreutils}/bin/mktemp "$dir/stdin-XXXXXX.txt")" || return 1
        ${pkgs.coreutils}/bin/chmod 600 "$tmp"
      fi

      {
        if [[ -n "$tmp" ]]; then
          if _hc_capture_stdin "$tmp"; then
            has_stdin=1
            hc_args+=(-f "$tmp")
          fi
        fi

        if (( $#prompt_words == 0 )); then
          if (( has_stdin )); then
            prompt_words=("Explain or summarize the attached piped output.")
          elif (( ! has_files )); then
            print -u2 -- "Usage: ask|?? [-p profile] [--new] [-b|--background] [--ui] [-f file] [-i image] <question>"
            return 2
          fi
        fi

        local -a cmd=("$_HC_BIN" ask --source cli)
        (( use_print )) && cmd+=(--print)
        cmd+=("''${hc_args[@]}")
        (( $#prompt_words > 0 )) && cmd+=(-- "''${prompt_words[@]}")

        "''${cmd[@]}" </dev/null
        local rc=$?
        if (( rc == 0 && (is_bg || ! use_print) )); then
          ${pkgs.procps}/bin/pkill -USR1 -f 'waybar-hey-computer watch' 2>/dev/null || true
        fi
        return $rc
      } always {
        [[ -n "$tmp" ]] && ${pkgs.coreutils}/bin/rm -f -- "$tmp"
      }
    }

    alias '??'='noglob _hc_ask'
    alias ask='noglob _hc_ask'

    _hc_precmd() {
      _HC_LAST_EXIT=$?
    }
    precmd_functions=(_hc_precmd ''${precmd_functions[@]:#_hc_precmd})

    _hc_wtf() {
      emulate -L zsh
      local last_exit="''${_HC_LAST_EXIT:-$?}"
      local use_print=1 is_bg=0
      local -a hc_args extra_words

      while (( $# > 0 )); do
        case "$1" in
          --print)
            use_print=1
            shift
            ;;
          --ui|--view|--toast|--no-print)
            use_print=0
            shift
            ;;
          -b|--background)
            is_bg=1
            use_print=0
            hc_args+=(-b)
            shift
            ;;
          -p|--profile)
            if (( $# < 2 )); then
              print -u2 -- "wtf: option $1 requires an argument"
              return 2
            fi
            hc_args+=("$1" "$2")
            shift 2
            ;;
          --profile=*)
            hc_args+=("$1")
            shift
            ;;
          --)
            shift
            extra_words+=("$@")
            break
            ;;
          *)
            extra_words+=("$@")
            break
            ;;
        esac
      done

      local last_cmd
      last_cmd="$(fc -lLn -1 2>/dev/null || fc -ln -1 2>/dev/null || true)"
      last_cmd="''${last_cmd#"''${last_cmd%%[![:space:]]*}"}"
      last_cmd="''${last_cmd%"''${last_cmd##*[![:space:]]}"}"
      [[ -z "$last_cmd" ]] && last_cmd="(unavailable)"

      local dir tmp pane_info="" scrollback=""
      dir="$(_hc_runtime_dir)" || return 1
      tmp="$(${pkgs.coreutils}/bin/mktemp "$dir/wtf-XXXXXX.txt")" || return 1
      ${pkgs.coreutils}/bin/chmod 600 "$tmp"

      {
        if [[ -n "''${TMUX:-}" ]]; then
          local -a t_args=()
          [[ -n "''${TMUX_PANE:-}" ]] && t_args=(-t "$TMUX_PANE")
          pane_info="$(command tmux display-message "''${t_args[@]}" -p '#{session_name}:#{window_index}.#{pane_index}' 2>/dev/null || true)"
          scrollback="$(command tmux capture-pane "''${t_args[@]}" -p -J -S -60 2>/dev/null | ${pkgs.gnused}/bin/sed -e :a -e '/^[[:space:]]*$/{$d;N;ba' -e '}' || true)"
          [[ -z "$scrollback" ]] && scrollback="(pane is currently blank)"
        else
          scrollback="(not running inside tmux; scrollback unavailable)"
        fi

        {
          printf '# Terminal failure context\n'
          printf -- '- Working directory: %s\n' "$PWD"
          printf -- '- Last command: %s\n' "$last_cmd"
          printf -- '- Exit status: %s\n' "$last_exit"
          printf -- '- Shell: zsh %s\n' "''${ZSH_VERSION:-unknown}"
          [[ -n "$pane_info" ]] && printf -- '- Tmux pane: %s\n' "$pane_info"
          printf '\n## Recent terminal output (last ~60 lines)\n%s\n' "$scrollback"
        } > "$tmp"

        local prompt="Explain why my last shell command failed (or what happened if exit status is 0) and give the exact fix or next command to run."
        if (( $#extra_words > 0 )); then
          prompt+=" Additional question: ''${extra_words[*]}"
        fi

        local -a cmd=("$_HC_BIN" ask --new --source cli)
        (( use_print )) && cmd+=(--print)
        cmd+=("''${hc_args[@]}" -f "$tmp" -- "$prompt")

        "''${cmd[@]}" </dev/null
        local rc=$?
        if (( rc == 0 && (is_bg || ! use_print) )); then
          ${pkgs.procps}/bin/pkill -USR1 -f 'waybar-hey-computer watch' 2>/dev/null || true
        fi
        return $rc
      } always {
        ${pkgs.coreutils}/bin/rm -f -- "$tmp"
      }
    }

    alias wtf='noglob _hc_wtf'

    _hc_at() {
      emulate -L zsh
      local dir tmp="" attach="" request="$*" trimmed

      if [[ ! -t 0 ]]; then
        dir="$(_hc_runtime_dir)" || return 1
        tmp="$(${pkgs.coreutils}/bin/mktemp "$dir/at-stdin-XXXXXX.txt")" || return 1
        ${pkgs.coreutils}/bin/chmod 600 "$tmp"
      fi

      {
        if [[ -n "$tmp" ]]; then
          if _hc_capture_stdin "$tmp"; then
            attach="$tmp"
          fi
        fi

        trimmed="$request"
        trimmed="''${trimmed#"''${trimmed%%[![:space:]]*}"}"
        trimmed="''${trimmed%"''${trimmed##*[![:space:]]}"}"

        if [[ -z "$trimmed" ]]; then
          if [[ -n "$attach" ]]; then
            request="Generate a runnable zsh command to process or address the attached piped input."
          else
            print -u2 -- "Usage: @ <describe the command you want>"
            return 2
          fi
        fi

        if _hc_gen_cmd "$request" "$attach"; then
          if [[ -t 1 ]]; then
            print -rz -- "$REPLY"
          else
            print -r -- "$REPLY"
          fi
          return 0
        else
          print -u2 -- "@: ''${_HC_GEN_ERR:-failed to generate command}"
          return 1
        fi
      } always {
        [[ -n "$tmp" ]] && ${pkgs.coreutils}/bin/rm -f -- "$tmp"
      }
    }

    alias '@'='noglob _hc_at'

    _hc_zle_generate() {
      emulate -L zsh
      local query="$BUFFER"
      query="''${query#"''${query%%[![:space:]]*}"}"
      query="''${query%"''${query##*[![:space:]]}"}"
      if [[ -z "$query" ]]; then
        zle -M "Ask Computer: type a description first, then press Alt+a"
        return 0
      fi

      zle -M "Ask Computer: generating command…"
      zle -R

      if _hc_gen_cmd "$query"; then
        zle split-undo
        BUFFER="$REPLY"
        CURSOR=''${#BUFFER}
        zle -M ""
      else
        zle -M "Ask Computer failed: ''${_HC_GEN_ERR:-unknown error}"
      fi
      zle -R
    }
    zle -N _hc_zle_generate

    _hc_bind_zle() {
      bindkey -M viins '^[a' _hc_zle_generate
      bindkey -M vicmd '^[a' _hc_zle_generate
    }
    _hc_bind_zle
    zvm_after_init_commands+=(_hc_bind_zle)
  ''
