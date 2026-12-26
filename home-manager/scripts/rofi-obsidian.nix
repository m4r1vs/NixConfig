{
  pkgs,
  scripts,
  systemArgs,
  helpers,
  host,
  lib,
  ...
}: {
  rofi-obsidian = helpers.mkScript {
    name = "rofi-obsidian";
    runtimeInputs = [pkgs.coreutils pkgs.findutils pkgs.gnused] ++ lib.optional (!host.isDarwin) pkgs.gawk;
    text =
      # bash
      ''
        VAULT_NAME="${systemArgs.obsidianVault or "Obsidian Vault"}"
        VAULT_PATH="$HOME/Documents/$VAULT_NAME"

        if [ $# -eq 0 ]; then
          if [ ! -d "$VAULT_PATH" ]; then
            ${scripts.nixos-notify} -n nix-mascot-confused -e "Vault not found:" "$VAULT_PATH" || true
            exit 0
          fi
          cd "$VAULT_PATH" || exit 0
          find . -name "*.md" -not -path '*/.*' | sed 's|^\./||; s|\.md$||' | sort${
          lib.optionalString (!host.isDarwin) ''
            | {
                         ${helpers.rofiLayout "obsidian"}
                         # The folder is in its own column, and an empty one keeps it
                         gawk '{
                           name = $0
                           sub(/^.*\//, "", name)
                           folder = substr($0, 1, length($0) - length(name) - 1)
                           gsub("/", " / ", folder)
                           printf "%s\0glyph\x1f%s\x1fmeta\x1f%s\x1finfo\x1f%s\n", name, folder == "" ? " " : folder, $0, $0
                         }'
                       }''
        } || true
        else
          NOTE="${
          if host.isDarwin
          then "$*"
          else "\${ROFI_INFO:-$*}"
        }"
          ENCODED_NOTE=$(${pkgs.jq}/bin/jq -rn --arg q "$NOTE" '$q|@uri|gsub("%2F"; "/")')
          ENCODED_VAULT=$(${pkgs.jq}/bin/jq -rn --arg q "$VAULT_NAME" '$q|@uri')

          ${helpers.openUrl} "obsidian://open?vault=$ENCODED_VAULT&file=$ENCODED_NOTE" &>/dev/null &
          ${scripts.nixos-notify} -u low -n nix-mascot-with-notebook -t 1200 -h string:synchronous:rofi-obsidian -e "Opened in Obsidian:" "$NOTE" || true
        fi
        exit 0
      '';
  };
}
