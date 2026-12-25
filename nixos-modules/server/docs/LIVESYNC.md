# Obsidian vault sync (Self-hosted LiveSync)

The vault syncs through a CouchDB on `nixner` with [Self-hosted LiveSync](https://github.com/vrtmrz/obsidian-livesync). The content, file names and sizes are encrypted on the devices; the server only sees encrypted chunks.

| Part | Where |
| --- | --- |
| Server | `services/livesync-couchdb.nix`, configured in `hosts/nixner/livesync.nix`, `https://livesync.niveri.dev` |
| Desktops, Android | Community plugin "Self-hosted LiveSync" in Obsidian. Syncs only while Obsidian is open. |
| `brainix` | `services/livesync-cli.nix` (`pkgs/livesync-cli`), always running, vault in `/var/lib/hey-computer/vault` |

## How it is set up

- **Reachable paths:** nginx passes on only the vault's database, `/` (server identity) and `/_session`. CouchDB's admin interface, configuration and accounts answer on `127.0.0.1:5984` on `nixner` only.
- **Accounts:** the devices share the account `obsidian`, which is admin of the database `obsidian` and nothing else. The server admin is in `secrets/couchdb-admin.age`.
- **"Overwrite server" (Rebuild) fails in the plugin**, because it deletes the database, which needs the server admin. Use the server reset below. Every device, the first one included, joins through *Fetch*.
- **Periodic sync, not "LiveSync" mode:** the continuous mode can stop without a notice ([#1401](https://github.com/vrtmrz/obsidian-livesync/issues/1401)). Every device syncs every 10 s, and on save, file open and start.
- **`uuid` in `hosts/nixner/livesync.nix`** ties the devices' checkpoints to this server. Do not change it.
- **Settings:** Hidden File Sync covers all of `.obsidian`, except the window layout (`workspace*.json`), LiveSync's own folder and temporary files. For `appearance.json` and `snippets/theme.css`, which `custom-wallpaper-theme` writes, the newest version wins, so the last wallpaper change sets the colours everywhere. The CLI skips hidden files, so `brainix` has no `.obsidian`.

**There is no backup.** Deletions reach every device. Old versions exist only in the plugin's Document History, in each device's local database.

## Add a device

Never run Obsidian Sync, or any other sync, on the same vault.

1. On a working device, run *Self-hosted LiveSync: Copy settings as a new Setup URI* and choose a passphrase for it.
2. On the new device, create an **empty** vault called `Marius' Remote Vault` (scripts and `obsidian://` links depend on the name), turn off the core plugin *Sync*, then install and enable *Self-hosted LiveSync*.
3. Choose *I am adding a device to an existing synchronisation setup* → *Use a Setup URI*, then *Overwrite all with remote files*.
4. When it is done, open Sync Settings, choose the preset *Periodic w/ batch* and press *Apply*, then turn on *Sync on Save* and set the interval to 10 s. A Fetch leaves all automatic syncing off, so without this step nothing syncs, although the plugin looks finished.
5. Turn on Hidden File Sync with *Fetch* (General Settings → Advanced features, then Sync Settings → Hidden Files), and restart Obsidian.

## The first device, or starting over

`hosts/nixner/livesync-setup-uri.sh <file>` writes a Setup URI with a new encryption passphrase. It is valid until the end of a fixed seven-day window. Keep the passphrase and the ID recovery code in the password manager.

**Let the CLI connect to a new database first.** The plugin (1.0.58) creates it without the marker for normalised path names, and then refuses its own Fetch without a message: `flag_fetch.md` stays in the vault and nothing is uploaded. The CLI sets the marker:

```bash
D=$(mktemp -d) && mkdir "$D/db" "$D/vault"
cli=(nix run ~/NixConfig#nixosConfigurations.brainix.pkgs.livesync-cli -- "$D/db" --settings "$D/settings.json" --vault "$D/vault")   # on x86_64-linux
"${cli[@]}" setup '<Setup URI>'
"${cli[@]}" fetch --force --write-settings
```

Then choose *adding a device* on the first device as well, *Compare time and take newer*, keep the local files, and follow step 4 above. Run *Sync now* and leave Obsidian open until the upload is done (about 10 minutes for 370 MB). Turn on Hidden File Sync with *Overwrite* there.

To check the upload, fetch it into an empty vault with the commands above and compare checksums.

## brainix

`livesync-vault` is the CLI with the service's paths. It refuses to run next to the service, since only one process may use the database.

```bash
# First setup, and recovery: the vault directory has to be empty
ssh brainix
sudo systemctl stop hey-computer livesync-cli
sudo mv /var/lib/hey-computer/vault /var/lib/hey-computer/vault.old
sudo install -d -m 0700 -o hey-computer -g hey-computer /var/lib/hey-computer/vault
sudo -u hey-computer livesync-vault setup '<Setup URI>'       # asks for its passphrase
sudo -u hey-computer livesync-vault fetch --force --write-settings
sudo -u hey-computer touch /var/lib/hey-computer/livesync/bootstrapped
sudo systemctl start livesync-cli hey-computer
```

The service starts only when `bootstrapped` exists. Look at a single note with `livesync-vault info <note>`, `cat`, `cat-rev` and `resolve`.

**The service stops with "too many files are missing":** it found more than 10 % of the vault gone and refuses to delete those on every device. Look at `/var/lib/hey-computer/vault` first. If the files should be there, run the recovery above. Only if you deleted them on purpose:

```bash
sudo systemctl stop livesync-cli
sudo -u hey-computer livesync-vault --ignore-offline-deletion-limit mirror
sudo systemctl reset-failed livesync-cli && sudo systemctl start livesync-cli
```

## Updates

Read the [release notes](https://github.com/vrtmrz/obsidian-livesync/releases), then update both sides at the same time:

1. `pkgs/livesync-cli/default.nix`: version, `hash` and `npmDepsHash`. Push it to `main` to deploy it, see [BRAINIX.md](./BRAINIX.md#deploying-updates-brainix).
2. The plugin on every device. Obsidian does not update community plugins by itself.

## Change the devices' password

```bash
cd secrets && agenix -e couchdb-livesync-password.age   # 64 hex characters, no newline
```

After the deployment, enter it on every device (Remote Configuration) and on `brainix` in `/var/lib/hey-computer/livesync/settings.json` (stop the service first). Five wrong passwords lock that address out for five minutes.

## Reset the server

This deletes the server's copy. Do it only while one device has the complete vault.

```bash
ssh nixner
sudo sh -c 'P=$(sed -n "s/^admin *= *//p" /run/agenix/couchdb-admin); printf "user = \"admin:%s\"\n" "$P" | curl -K - -X DELETE http://127.0.0.1:5984/obsidian'
sudo systemctl restart livesync-couchdb-provision
```

Then set up every device again, starting with the complete one.
