# Nix Cache & CI Builds (`nix-cache.niveri.dev`)

GitHub Actions builds the closures of our servers on every push to `main`, those of our workstations once a night, and uploads them to a private cache. `comin` deploys a server only once its closure is there, and `rebuild` on a workstation downloads what it would otherwise compile.

```mermaid
flowchart LR
  Push["push to main"] --> CI["GitHub Actions<br/>one job per host"]
  CI -->|"upload (OIDC)"| Niks3["niks3 on nixner"]
  Niks3 <--> GCS["Cloud Storage<br/>nixner-nix-cache"]
  CI -->|"servers: move deploy-HOST"| Comin["comin"]
  Niks3 -->|"read (password)"| Comin
  Niks3 -->|"read (password)"| Rebuild["rebuild"]
```

| File | Purpose |
|---|---|
| [`hosts/nixner/nix-cache.nix`](../../../hosts/nixner/nix-cache.nix) | niks3 server, garbage collection, nginx with the read password |
| [`hosts/nixner/gcp-nix-cache/apply.sh`](../../../hosts/nixner/gcp-nix-cache/apply.sh) | Bucket, service account and HMAC key (idempotent) |
| [`hosts/nix-cache.nix`](../../../hosts/nix-cache.nix) | `configured.nixCache.enable`, the client side |
| [`.github/workflows/build.yml`](../../../.github/workflows/build.yml) | Which servers are built on every push |
| [`.github/workflows/workstations.yml`](../../../.github/workflows/workstations.yml) | Which workstations are built every night, and on which runner |
| [`ci/`](../../../ci) | The scripts these jobs run |

## `rebuild` never depends on the pipeline

A manual `rebuild` evaluates the local checkout, downloads what the cache has and builds the rest. It does not look at GitHub or at the `deploy-*` branches, and it works the same while CI is running, after it failed, or without the cache. The settings in `hosts/nix-cache.nix` limit what a broken cache can cost; measured on nixbook:

| Cache | Delay |
|---|---|
| Wrong or missing password | 1 s |
| Connection refused (niks3 or nginx stopped) | 2 s |
| nixner unreachable | 16 s |
| Accepts connections but never answers | 32 s |

Nix then leaves the cache alone for a minute and tries again.

## How a push reaches a host

1. `build` evaluates the host. If the cache has the closure already (a change to the docs, say), it only moves the pin.
2. Otherwise it builds. Every finished derivation is uploaded right away, so a failed or cancelled run is not wasted.
3. The pin named after the host keeps its current closure from being garbage collected.
4. For brainix and nixner, `advance` moves `deploy-brainix`/`deploy-nixner` to the commit. It only moves forward, unless `main` itself was rewritten.

Servers finish a running build and continue with the newest commit. Workstations start over with it.

**nixbook** is different: darwin-shims compiles with the local Xcode and macOS ties its permissions to that build, so it is always built on nixbook. CI builds everything that does not contain it (`ci/nixbook-packages.sh`).

## Operations

### Deploy a server without CI

```bash
git push origin main:deploy-brainix
```

The server builds what the cache lacks. For brainix, do [the closure push](./BRAINIX.md#closure-push-without-ci) first, it has 2 vCPUs.

### Add a host

Add its host key to `nix-cache-netrc.age` in `secrets/secrets.nix` and rekey, set `configured.nixCache.enable = true`, and add it to the matrix in `build.yml` (server) or `workstations.yml`.

### Inspect

```bash
ssh nixner 'systemctl status niks3 niks3-gc.timer; journalctl -u niks3 -n 50 --no-pager'
curl -s https://nix-cache.niveri.dev/api/cache-stats | jq
gcloud storage du -s gs://nixner-nix-cache
```

### Pins

`niks3 pins list` shows one pin per host, plus `npu-dictate-speaker-model`: upstream replaced that file (only its metadata changed), so the hash in npu-dictate no longer matches the download. The pin can go once npu-dictate fetches it from a fixed revision:
`https://huggingface.co/csukuangfj/speaker-embedding-models/resolve/a8055d6daef723a6a4ecf4de233708575bf4994f/wespeaker_en_voxceleb_CAM%2B%2B.onnx`

### The bucket grows too large

Unpinned closures are removed after 7 days (`niks3-gc`, daily at 05:15). Lower `services.niks3.gc.olderThan`. An alert fires at 150 and at 300 GiB.

### Start over

If the database on nixner is lost, the bucket holds objects that nothing refers to. Nothing in it is worth a backup:

```bash
ssh nixner 'sudo systemctl stop niks3.socket niks3 && sudo -u postgres dropdb niks3'
gcloud storage rm --recursive "gs://nixner-nix-cache/**"
ssh nixner 'sudo systemctl restart postgresql-setup && sudo systemctl start niks3.socket niks3'
gh workflow run build.yml
gh workflow run workstations.yml
```

### Rotate credentials

- **Storage key:** delete `secrets/nix-cache-s3-*.age`, run `apply.sh`, deploy nixner, then deactivate the old key.
- **Read password:** replace `nix-cache-netrc.age`, `nix-cache-htpasswd.age` and the GitHub secret `NIX_CACHE_READ_PASSWORD` together. Hosts build locally until they have the new one.
- **Signing key:** put the new key first in `signKeyFiles`, add its public key in `hosts/nix-cache.nix`, and drop the old one once every host is deployed.

## Trust

Whoever can upload can put software on every host. niks3 accepts uploads only from `build-host.yml` on `main` of this repository, and the workflow pins third-party actions to commits. Update those pins deliberately. Hosts get a read-only password; the API token of niks3 has admin rights and stays on nixner.
