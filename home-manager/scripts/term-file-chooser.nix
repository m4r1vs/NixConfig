{
  pkgs,
  helpers,
  ...
}: {
  term-file-chooser = helpers.mkScript {
    name = "term-file-chooser";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.ghostty
      pkgs.yazi
    ];
    text = ''
      # Contract (xdg-desktop-portal-termfilechooser(5)):
      #   $1 multiple  $2 directory  $3 save  $4 suggested path  $5 output file  $6 loglevel
      # The suggested path comes from the (possibly sandboxed) app, so it must
      # never pass through a shell: arguments are handed to ghostty as argv.
      multiple="''${1:-0}"
      directory="''${2:-0}"
      save="''${3:-0}"
      path="''${4:-$HOME}"
      out="''${5:-}"
      loglevel="''${6:-0}"

      if [ "$loglevel" -ge 4 ] 2>/dev/null; then
        set -x
      fi

      plugin_path="''${XDG_CONFIG_HOME:-$HOME/.config}/yazi/plugins/term-file-chooser.yazi/main.lua"
      plugin_ok=0
      if [ -f "$plugin_path" ]; then
        plugin_ok=1
      fi

      mode=""
      save_name=""
      start_path="$path"
      args=()

      if [ "$save" = "1" ] && [ "$plugin_ok" -eq 1 ]; then
        mode="save"
        if [ -d "$path" ]; then
          start_path="$path"
          save_name=""
        else
          save_dir="$(dirname -- "$path")"
          save_name="$(basename -- "$path")"
          if [ -d "$save_dir" ]; then
            start_path="$save_dir"
          else
            start_path="$HOME"
          fi
        fi
      elif [ "$save" = "1" ]; then
        args=(--chooser-file="$out")
      elif [ "$directory" = "1" ]; then
        mode="directory"
        if [ "$plugin_ok" -eq 0 ]; then
          args=(--chooser-file="$out" --cwd-file="$out.1")
        fi
      elif [ "$multiple" = "1" ]; then
        mode="open-multi"
        args=(--chooser-file="$out")
      else
        mode="open"
        args=(--chooser-file="$out")
      fi

      rc=0
      if [ "$plugin_ok" -eq 1 ] && [ -n "$mode" ]; then
        env \
          TERM_FILE_CHOOSER_MODE="$mode" \
          TERM_FILE_CHOOSER_OUT="$out" \
          TERM_FILE_CHOOSER_NAME="$save_name" \
          ghostty --class=ghostty.yazi -e \
          yazi "''${args[@]}" -- "$start_path" || rc=$?
      else
        ghostty --class=ghostty.yazi -e \
          yazi "''${args[@]}" -- "$start_path" || rc=$?
      fi

      if [ "$directory" = "1" ] && [ "$plugin_ok" -eq 0 ]; then
        if [ ! -s "$out" ] && [ -s "$out.1" ]; then
          cat -- "$out.1" > "$out"
        fi
        rm -f -- "$out.1"
      fi

      exit "$rc"
    '';
  };
}
