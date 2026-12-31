# Hosting Bun & SvelteKit Apps (`bun-sites`)

Web apps on `nixner` are hosted with the reusable NixOS module [`nixos-modules/server/services/bun-sites.nix`](../services/bun-sites.nix) and configured per host in [`hosts/nixner/sites.nix`](../../../hosts/nixner/sites.nix).

See also:
- [Server & Deployment Architecture (`DEPLOYMENT.md`)](./DEPLOYMENT.md) — `comin` GitOps, DNS, security model, and rollback runbooks
- [PostgreSQL & GCS Backups (`POSTGRES.md`)](./POSTGRES.md) — adding a local Postgres database and static user for stateful apps

---

## Module Reference (`configured.server.services.bun-sites`)

Top-level options:

| Option | Type | Default | Description |
| :--- | :--- | :--- | :--- |
| `enable` | `bool` | `false` | Enables Nginx, ACME, the `deploy` user, and per-site systemd units. |
| `acmeEmail` | `singleLineStr` | `"marius.niveri@gmail.com"` | Let's Encrypt registration email (HTTP-01 challenges on ports 80/443). |
| `sites` | `attrsOf submodule` | `{}` | Map of site name (`<name>`) to site configuration. |

Per-site options (`sites.<name>.*`):

| Option | Type | Default | Description |
| :--- | :--- | :--- | :--- |
| `domain` | `singleLineStr` | *(required)* | Primary domain served over HTTPS (`forceSSL` + `enableACME`). |
| `redirectDomains` | `listOf singleLineStr` | `[]` | Additional domains with ACME TLS that 301-redirect (`globalRedirect`) to `https://<domain>`. |
| `binary` | `singleLineStr` | `<name>` | Executable name under `/nix/var/nix/profiles/sites/<name>/bin/`. |
| `user` | `nullOr singleLineStr` | `null` | Static Linux user/group to run as. Uses `DynamicUser = true` when `null`. Set this for stateful apps needing PostgreSQL peer auth. |
| `environment` | `attrsOf str` | `{}` | Extra environment variables merged with the defaults below. |
| `environmentFiles` | `listOf path` | `[]` | Files with secret environment variables (agenix paths). Add the `.age` file to the unit's `restartTriggers`, see `hosts/nixner/stremio-watchlist.nix`. |
| `after` | `listOf singleLineStr` | `[]` | Additional systemd units to start after (e.g. `["postgresql.service"]`). |
| `requires` | `listOf singleLineStr` | `[]` | Additional systemd units required by the site (e.g. `["postgresql.service"]`). |
| `timeoutStopSec` | `singleLineStr` | `"10s"` | Maximum time systemd waits for graceful `SIGTERM` shutdown before `SIGKILL`. |
| `sshDeployKeys` | `listOf singleLineStr` | `[]` | Public SSH keys allowed to `nix copy` and `activate` this site via the `deploy` user. |

---

## Runtime & Reverse-Proxy Contract

For each site `<name>`, `bun-sites.nix` generates:

1. **Systemd unit (`site-<name>.service`):**
   - `ConditionPathExists = "/nix/var/nix/profiles/sites/<name>/bin/<binary>"` — unit stays inactive cleanly before the first push-deploy.
   - `ExecStart = "/nix/var/nix/profiles/sites/<name>/bin/<binary>"` with `Restart = "always"`, `RestartSec = "2s"`, `TimeoutStopSec = "10s"` (overridable via `timeoutStopSec`).
   - `RuntimeDirectory = "site-<name>"` (`0755`) and `UMask = "0000"` so Nginx can connect to the Unix socket.
   - Hardening: `PrivateTmp`, `ProtectHome`, `NoNewPrivileges`, `ProtectSystem = "strict"`, and `DynamicUser = true` (when `user == null`).
   - **Injected environment variables:**
     - `NODE_ENV=production`
     - `ORIGIN=https://<domain>`
     - `SOCKET_PATH=/run/site-<name>/server.sock`
     - Plus any entries in `site.environment`.
2. **Nginx virtual host:**
   - Opens firewall TCP ports `80` and `443`.
   - Enables Let's Encrypt HTTP-01 (`enableACME = true`, `forceSSL = true`).
   - Enables `brotli on`, `brotli_static on`, `brotli_types *`, plus `recommendedOptimisation`, `recommendedProxySettings`, `recommendedTlsSettings`, and `recommendedGzipSettings`.
   - Logs errors at `info` to journald (`logError = "stderr info"`) and writes enriched `detailed` access logs (`$host`, `$request_time`, `$upstream_response_time`, `$upstream_status`, TLS cipher/protocol) rotated daily for 30 days (`maxsize = "100M"`).
   - Proxies `/` to `http://unix:/run/site-<name>/server.sock` with `proxyWebsockets = true`.

### App Requirements (SvelteKit + Bun)

Apps use [`svelte-adapter-bun`](https://github.com/gornostay25/svelte-adapter-bun) in `svelte.config.js`:

```js
adapter({
  out: "build",
  serveAssets: true,
  precompress: true
})
```

- `svelte-adapter-bun` natively reads `SOCKET_PATH` and binds the Unix domain socket instead of a TCP port.
- `ORIGIN` is used by SvelteKit's CSRF check and server load functions.
- `precompress: true` emits `.br`/`.gz` assets alongside static files.
- **Graceful shutdown:** `svelte-adapter-bun` closes the HTTP server on `SIGTERM` and emits `sveltekit:shutdown` without calling `process.exit(0)`. Any app that creates background `setInterval`/`setTimeout` timers, SSE streams, or DB pools (`pg.Pool`) **must** `.unref()` timers and close pools/streams in a `process.once("sveltekit:shutdown", ...)` handler so Bun exits promptly instead of hitting `TimeoutStopSec`.

---

## Nix Packaging Patterns

We always ship a wrapper around `pkgs.bun` executing `$out/dist/index.js` (`makeWrapper`) rather than `bun build --compile`: compiled standalone binaries break easily with SvelteKit static asset layouts, SSR external packages, and native modules.

Two packaging patterns are used across the hosted apps:

### Pattern A: `bun2nix` (used by `homepage`, `josis-art`)

Best when the repo uses `bun.lock` exclusively and regenerates `bun.nix` via `postinstall` (`bun2nix -o bun.nix`):

```nix
stdenv.mkDerivation {
  pname = "my-app";
  version = "0.1.0";
  meta.mainProgram = "my-app";
  src = ./.;

  nativeBuildInputs = [
    bun2nix.packages.${system}.default.hook
    pkgs.makeWrapper
  ];
  bunDeps = bun2nix.packages.${system}.default.fetchBunDeps {
    bunNix = ./bun.nix;
  };
  # Avoids hardlink/reflink failures inside unprivileged GitLab CI containers.
  bunInstallFlags = [
    "--linker=isolated"
    "--backend=copyfile"
  ];

  buildPhase = ''
    export LD_LIBRARY_PATH=${lib.makeLibraryPath [pkgs.stdenv.cc.cc.lib]}:$LD_LIBRARY_PATH
    bun run build
    bun run check
  '';
  installPhase = ''
    mkdir -p $out/dist $out/bin
    makeWrapper ${lib.getExe pkgs.bun} $out/bin/my-app \
      --run "cd $out/dist" \
      --add-flags "$out/dist/index.js" \
      --set NODE_ENV production
    cp -R ./build/* $out/dist/
  '';
}
```

**Pitfalls to remember:**
- Always keep `bunInstallFlags = ["--linker=isolated" "--backend=copyfile"]` so `nix build` works reliably in Docker-based CI runners where `sandbox = false`.
- Any package imported at SSR runtime must be bundled into `./build` or placed in `node_modules` inside `$out/dist` (e.g. `homepage` bundles `zod` into its SSR output because `bun2nix` doesn't copy `node_modules` into `$out/dist`).

### Pattern B: `buildNpmPackage` + Bun runtime (used by `TerraTracker`)

Useful when a project has `package-lock.json` and runtime dependencies (like `pg` / `kysely`) that stay external to the Vite SSR bundle:

1. Build the SvelteKit output with `pkgs.buildNpmPackage`, then prune and ship production `node_modules`:
   ```nix
   installPhase = ''
     runHook preInstall
     mkdir -p $out
     mv build/* $out/
     npm prune --omit=dev
     cp -R node_modules $out/node_modules
     cp package.json $out/package.json
     runHook postInstall
   '';
   ```
   Shipping pruned `node_modules` and `package.json` inside `$out/dist` prevents Bun from attempting runtime auto-install against the read-only `/nix/store`.
2. Wrap with `makeWrapper ${bun}/bin/bun $out/bin/<binary> --run "cd $out/dist" --add-flags "$out/dist/index.js"`.

---

## Onboarding a New Bun App

### 1. Generate a dedicated SSH deploy keypair

```bash
ssh-keygen -t ed25519 -N "" -C "deploy-<name>@gitlab-ci" -f /tmp/id_deploy_<name>
```

Keep the public key (`/tmp/id_deploy_<name>.pub`) for step 2 and base64-encode the private key for step 4:

```bash
base64 -w 0 /tmp/id_deploy_<name>   # Linux
base64 -i /tmp/id_deploy_<name> | tr -d '\n'   # macOS
```

Delete `/tmp/id_deploy_<name>*` once saved in GitLab CI variables.

### 2. Register the site in `NixConfig`

1. Add the site to [`hosts/nixner/sites.nix`](../../../hosts/nixner/sites.nix):
   ```nix
   my-app = {
     domain = "my-app.niveri.dev";
     binary = "my-app";
     sshDeployKeys = [
       "ssh-ed25519 AAAA... deploy-my-app@gitlab-ci"
     ];
   };
   ```
   (If the app needs PostgreSQL, also set `user`, `after`, `requires`, and `environment.DATABASE_URL` — see [POSTGRES.md](./POSTGRES.md#adding-a-new-database-and-app-user).)
2. If using a new domain or explicit DNS record (outside the `*.niveri.dev` wildcard), add it to [`hosts/nixner/dns.nix`](../../../hosts/nixner/dns.nix) and **increment the zone's SOA serial** (`YYYYMMDDNN`).
3. Verify evaluation (`nix build --dry-run .#checks.x86_64-linux.eval-hosts`), commit, and push to `NixConfig` `main`.
4. Wait about a minute until CI has built the new config and `comin` on `nixner` has activated it (check `gh run list`, then `comin status`).

### 3. Configure GitLab CI in the app repository

Add a Protected + Masked CI/CD variable in GitLab (`Settings → CI/CD → Variables`):
- `DEPLOY_SSH_KEY_B64`: single-line base64-encoded private key from step 1.

Add `.gitlab-ci.yml`:

```yaml
stages: [deploy]

deploy-nixner:
  stage: deploy
  image: nixos/nix:latest
  rules:
    - if: $CI_COMMIT_BRANCH == $CI_DEFAULT_BRANCH
  variables:
    NIX_CONFIG: |
      experimental-features = nix-command flakes
      accept-flake-config = true
      sandbox = false
    DEPLOY_HOST: "nixner.niveri.dev"
    DEPLOY_HOST_KEY: "nixner.niveri.dev ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIA0aIPE4+o4/VWVQKEpa9wLa7cSXHklXstx2E+UoUPks"
  before_script:
    - mkdir -p ~/.ssh && chmod 700 ~/.ssh
    - printf '%s\n' "$DEPLOY_HOST_KEY" > ~/.ssh/known_hosts
    - printf '%s' "$DEPLOY_SSH_KEY_B64" | base64 -d > ~/.ssh/id_deploy
    - chmod 600 ~/.ssh/id_deploy
  script:
    - nix build --print-build-logs .#default
    - STORE_PATH=$(readlink -f result)
    - |
      export NIX_SSHOPTS="-i $HOME/.ssh/id_deploy -o UserKnownHostsFile=$HOME/.ssh/known_hosts -o StrictHostKeyChecking=yes"
      nix shell --inputs-from . nixpkgs#openssh -c bash -euo pipefail -c "
        nix copy --no-check-sigs --to 'ssh-ng://deploy@${DEPLOY_HOST}' '${STORE_PATH}'
        ssh \$NIX_SSHOPTS 'deploy@${DEPLOY_HOST}' 'activate ${STORE_PATH}'
      "
```

### 4. Deploy and verify

Push to the app's default branch, wait for `deploy-nixner` to succeed, then confirm:

```bash
curl -I https://my-app.niveri.dev
ssh mn@nixner.niveri.dev "systemctl status site-my-app --no-pager && journalctl -u site-my-app -n 30 --no-pager"
```
