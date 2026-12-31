let
  marius = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIIN6sMTjk1LAXVX9qRKsB3VgsfqCfcJSeosgoYWTgSHW";
  worknix = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIHyXq6MxwAcn55nD22wBAdUC4gikMSF78zlT/MMQCbmx";
  desknix = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIIA8y3pICsx5j+ZhbMc1/R9ouxLWIo5K8nCcNQqfGapg";
  nixbook = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIG+pbZ5F6Pc8I+5kAYrMO1r9FoUNI7BSfrfrxd9kDNYC";
  brainix = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIDqkIX9ogJ+FSrGls3pa1iq1kw7OsyhWdia51sefVPpq";
  nixner = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIA0aIPE4+o4/VWVQKEpa9wLa7cSXHklXstx2E+UoUPks";
  worknixKeys = [
    marius
    worknix
    brainix
  ];
  wakewordKeys = [
    marius
    worknix
    desknix
  ];
  gitlabKeys = [
    marius
    worknix
    nixbook
    brainix
  ];
  nixCacheServerKeys = [
    marius
    nixner
  ];
in {
  "hey-computer-memory.age".publicKeys = worknixKeys;
  "hey-computer-notification-senders.age".publicKeys = worknixKeys;
  "hey-computer-whatsapp-allow.age".publicKeys = worknixKeys;
  "hey-computer-signal-allow.age".publicKeys = worknixKeys;
  "hey-computer-signal-account.age".publicKeys = worknixKeys;
  "google-workspace-client-secret.age".publicKeys = [
    marius
    worknix
    desknix
    brainix
  ];
  "slack-mcp-xoxc.age".publicKeys = worknixKeys;
  "slack-mcp-xoxd.age".publicKeys = worknixKeys;
  "gitlab-pat.age".publicKeys = gitlabKeys;
  # Read only by root while activating, see hosts/darwin/modules/code-signing.nix
  "nix-code-signing.age".publicKeys = [
    marius
    nixbook
  ];
  # Boot-unlocked headless GNOME Keyring password for brainix OAuth agent (SEC-8).
  "brainix-keyring-password.age".publicKeys = [
    marius
    brainix
  ];
  # Signs the hey-computer Android app: whoever has it can sign updates of the installed app.
  "hey-computer-android-keystore.age".publicKeys = [
    marius
    brainix
  ];
  "hey-computer-android-keystore-pass.age".publicKeys = [
    marius
    brainix
  ];
  # CouchDB of the Obsidian vault sync, see nixos-modules/server/docs/LIVESYNC.md
  "couchdb-admin.age".publicKeys = [
    marius
    nixner
  ];
  "couchdb-livesync-password.age".publicKeys = [
    marius
    nixner
  ];
  # Stremio addons on nixner (AIOStreams + AIOMetadata)
  "aiostreams-env.age".publicKeys = [
    marius
    nixner
  ];
  "aiometadata-env.age".publicKeys = [
    marius
    nixner
  ];
  "aiometadata-htpasswd.age".publicKeys = [
    marius
    nixner
  ];
  "mediathek-env.age".publicKeys = [
    marius
    nixner
  ];
  "mediathek-nginx.age".publicKeys = [
    marius
    nixner
  ];
  "yt-stremio-env.age".publicKeys = [
    marius
    nixner
  ];
  "yt-stremio-nginx.age".publicKeys = [
    marius
    nixner
  ];
  # The watchlist add-on: its own secrets, the login of the Stremio account (only nixner may have
  # it), and the token for Computer's access to the watchlist
  "stremio-watchlist-env.age".publicKeys = [
    marius
    nixner
  ];
  "stremio-auth-key.age".publicKeys = [
    marius
    nixner
  ];
  "stremio-watchlist-api-token.age".publicKeys = [
    marius
    brainix
  ];
  # Nix cache (niks3), see nixos-modules/server/docs/NIX-CACHE.md
  "nix-cache-s3-access-key.age".publicKeys = nixCacheServerKeys;
  "nix-cache-s3-secret-key.age".publicKeys = nixCacheServerKeys;
  "nix-cache-api-token.age".publicKeys = nixCacheServerKeys;
  "nix-cache-signing-key.age".publicKeys = nixCacheServerKeys;
  "nix-cache-htpasswd.age".publicKeys = nixCacheServerKeys;
  # The login of yannix, whose repository has the password
  "nix-cache-htpasswd-yannix.age".publicKeys = nixCacheServerKeys;
  # Read-only password for the cache, on every host that uses it
  "nix-cache-netrc.age".publicKeys = [
    marius
    nixner
    brainix
    worknix
    desknix
    nixbook
  ];
  # Shared multi-mic wakeword head (hey_puter) + per-host speaker voiceprints for npu-dictate.
  "npu-dictate-hey-puter.onnx.age".publicKeys = wakewordKeys;
  "npu-dictate-voiceprint-worknix.age".publicKeys = [
    marius
    worknix
  ];
  "npu-dictate-voiceprint-desknix.age".publicKeys = [
    marius
    desknix
  ];
}
