{
  pkgs,
  scripts,
  systemArgs,
  helpers,
  host,
  lib,
  ...
}:
# Only macOS. Linux has pkgs/menus
lib.optionalAttrs host.isDarwin {
  rofi-obsidian = helpers.mkScript {
    name = "rofi-obsidian";
    runtimeInputs = [pkgs.coreutils pkgs.findutils pkgs.gnused];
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
          find . -name "*.md" -not -path '*/.*' | sed 's|^\./||; s|\.md$||' | sort || true
        else
          NOTE="$*"
          ENCODED_NOTE=$(${pkgs.jq}/bin/jq -rn --arg q "$NOTE" '$q|@uri|gsub("%2F"; "/")')
          ENCODED_VAULT=$(${pkgs.jq}/bin/jq -rn --arg q "$VAULT_NAME" '$q|@uri')

          ${helpers.openUrl} "obsidian://open?vault=$ENCODED_VAULT&file=$ENCODED_NOTE" &>/dev/null &
          ${scripts.nixos-notify} -u low -n nix-mascot-with-notebook -t 1200 -h string:synchronous:rofi-obsidian -e "Opened in Obsidian:" "$NOTE" || true
        fi
        exit 0
      '';
  };
}
