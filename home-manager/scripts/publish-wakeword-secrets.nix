/*
Encrypt locally trained npu-dictate wakeword models and/or per-host speaker
voiceprint into NixConfig's agenix `secrets/` directory using the public keys
declared in `secrets/secrets.nix`.
*/
{
  pkgs,
  helpers,
  host,
  systemArgs,
  ...
}: {
  publish-wakeword-secrets = helpers.mkScript {
    name = "publish-wakeword-secrets";
    runtimeInputs = [
      pkgs.age
      pkgs.coreutils
      pkgs.git
      pkgs.jq
      pkgs.nix
    ];
    text = ''
      flake_path="${host.flakePath}"
      secrets_dir="$flake_path/secrets"
      secrets_nix="$secrets_dir/secrets.nix"
      data_dir="''${XDG_DATA_HOME:-$HOME/.local/share}/npu-dictate"
      target_host="${systemArgs.hostname}"

      do_models=false
      do_voiceprint=false
      while [ "$#" -gt 0 ]; do
        case "$1" in
          --models) do_models=true; shift ;;
          --voiceprint) do_voiceprint=true; shift ;;
          --host)
            if [ "$#" -lt 2 ]; then
              echo "publish-wakeword-secrets: --host requires a hostname" >&2
              exit 2
            fi
            target_host="$2"
            shift 2
            ;;
          -h|--help)
            cat <<'EOF'
      Usage: publish-wakeword-secrets [--models] [--voiceprint] [--host <hostname>]

      Encrypt local npu-dictate wakeword ONNX heads and/or speaker voiceprint into
      NixConfig's agenix secrets/ directory using the recipient keys in secrets/secrets.nix.
      With no flags, publishes both models and the current host's voiceprint.
      EOF
            exit 0
            ;;
          *)
            echo "publish-wakeword-secrets: unknown argument '$1'" >&2
            exit 2
            ;;
        esac
      done

      if ! "$do_models" && ! "$do_voiceprint"; then
        do_models=true
        do_voiceprint=true
      fi

      if [ ! -f "$secrets_nix" ]; then
        echo "publish-wakeword-secrets: missing $secrets_nix" >&2
        exit 1
      fi

      encrypt_secret() {
        local secret_name="$1"
        local src_file="$2"
        if [ ! -f "$src_file" ]; then
          echo "publish-wakeword-secrets: source not found: $src_file" >&2
          exit 1
        fi
        local keys_json
        if ! keys_json=$(nix eval --json --impure --expr "let s = import $secrets_nix; in if s ? \"$secret_name\" then s.\"$secret_name\".publicKeys else null" 2>/dev/null); then
          echo "publish-wakeword-secrets: failed to evaluate $secrets_nix" >&2
          exit 1
        fi
        if [ "$keys_json" = "null" ]; then
          echo "publish-wakeword-secrets: '$secret_name' is not declared in $secrets_nix" >&2
          echo "Add it to $secrets_nix (e.g. \"$secret_name\".publicKeys = [ marius $target_host ];) and retry." >&2
          exit 1
        fi

        local age_args=()
        local key
        while IFS= read -r key; do
          [ -n "$key" ] || continue
          age_args+=(-r "$key")
        done < <(jq -r '.[]' <<<"$keys_json")

        if [ "''${#age_args[@]}" -eq 0 ]; then
          echo "publish-wakeword-secrets: no public keys found for '$secret_name'" >&2
          exit 1
        fi

        local out_file="$secrets_dir/$secret_name"
        age "''${age_args[@]}" -o "$out_file" "$src_file"
        printf 'Encrypted %s -> %s (%d keys)\n' "$src_file" "$out_file" "$((''${#age_args[@]} / 2))"
      }

      if "$do_models"; then
        encrypt_secret "npu-dictate-hey-computer.onnx.age" "$data_dir/models/hey_computer.onnx"
        encrypt_secret "npu-dictate-hey-puter.onnx.age" "$data_dir/models/hey_puter.onnx"
      fi

      if "$do_voiceprint"; then
        encrypt_secret "npu-dictate-voiceprint-''${target_host}.age" "$data_dir/voiceprint.json"
      fi

      echo ""
      git -C "$flake_path" status -sb -- secrets/
      echo "Review and commit/push from $flake_path, then run 'rebuild' on each host."
    '';
  };
}
