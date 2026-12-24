#!/usr/bin/env bash
# Creates the Setup URI for the first LiveSync device, with a new encryption
# passphrase. Every other device gets its URI from a working device instead.
# See nixos-modules/server/docs/LIVESYNC.md
#
# Usage: livesync-setup-uri.sh <output file>
set -euo pipefail
umask 077

out="${1:?Usage: $0 <output file>}"
version="1.0.58"
if [ -e "$out" ]; then
  echo "$out exists, not overwriting the passphrase in it" >&2
  exit 1
fi

work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
curl -fsSL "https://codeload.github.com/vrtmrz/obsidian-livesync/tar.gz/refs/tags/$version" \
  | tar xz -C "$work" --strip-components=1 "obsidian-livesync-$version/utils"

# The generator only knows connection settings, so add what every device here
# shares: NFC file identity, files up to 100 MB, a sync every 10 s, and which
# hidden files to sync once Hidden File Sync is turned on.
generator="$work/utils/setup/generate_setup_uri.ts"
cat >"$work/extra" <<'EXTRA'
  Object.assign(settings, {
    pathNormalizationVersion: 1,
    syncMaxSizeInMB: 100,
    periodicReplicationInterval: 10,
    syncOnSave: true,
    syncInternalFilesTargetPatterns: String.raw`^\.obsidian(?:$|\/)`,
    syncInternalFilesIgnorePatterns: String.raw`\/node_modules\/, \/\.git\/, ^\.git\/, \/obsidian-livesync\/, \/workspace$, \/workspace.json$, \/workspace-mobile.json$, \.tmp$, \.DS_Store$`,
    syncInternalFileOverwritePatterns: String.raw`^\.obsidian\/appearance\.json$, ^\.obsidian\/snippets\/theme\.css$`,
  });
EXTRA
anchor='  const idRecoveryCode = configureIdDerivation(settings, environment);'
if [ "$(grep -cxF "$anchor" "$generator")" != 1 ]; then
  echo "The generator of $version changed, adapt this script" >&2
  exit 1
fi
awk -v anchor="$anchor" -v extra="$work/extra" \
  '{print} $0 == anchor {while ((getline line < extra) > 0) print line}' "$generator" >"$generator.new"
mv "$generator.new" "$generator"

LIVESYNC_HOST=${LIVESYNC_HOST:-https://livesync.niveri.dev}
LIVESYNC_USER=obsidian
LIVESYNC_DB=obsidian
LIVESYNC_PASS=${LIVESYNC_PASS:-$(ssh nixner sudo cat /run/agenix/couchdb-livesync-password)}
LIVESYNC_PASSPHRASE=$(openssl rand -base64 24)
export LIVESYNC_HOST LIVESYNC_USER LIVESYNC_DB LIVESYNC_PASS LIVESYNC_PASSPHRASE

cd "$work/utils"
uri=$(nix run nixpkgs#deno -- run --minimum-dependency-age=0 --config=./flyio/deno.jsonc \
  --frozen --lock=./flyio/deno.lock --allow-env ./setup/generate_setup_uri.ts)
{
  printf 'Vault encryption passphrase: %s\n' "$LIVESYNC_PASSPHRASE"
  printf '%s\n' "$uri"
} >"$out"
echo "Wrote $out. Store the encryption passphrase and the ID recovery code in the password manager, then delete the file."
