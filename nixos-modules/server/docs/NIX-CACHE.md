# Nix Cache & CI Builds (`nix-cache.niveri.dev`)

GitHub Actions builds the closures of our hosts on every push to `main` and uploads them to a private cache. `comin` deploys a server only once its closure is there, `rebuild` on a workstation downloads what it would otherwise compile, and worknix, desknix and nixbook upgrade themselves once a day.

```mermaid
flowchart LR
  Push["push to main"] --> CI["GitHub Actions<br/>one job per host"]
  CI -->|"upload (OIDC)"| Niks3["niks3 on nixner"]
  CI -->|"packages"| R2["Cloudflare R2<br/>nix-cache"]
  Niks3 <--> R2
  CI -->|"move deploy-HOST"| Comin["comin (servers),<br/>auto-upgrade (workstations)"]
  Niks3 -->|"read (password)"| Comin
  Niks3 -->|"read (password)"| Rebuild["rebuild"]
  R2 -->|"packages"| Rebuild
```

| File | Purpose |
|---|---|
| [`hosts/nixner/nix-cache.nix`](../../../hosts/nixner/nix-cache.nix) | niks3 server, garbage collection, size check, nginx with the read password |
| [`hosts/nix-cache.nix`](../../../hosts/nix-cache.nix) | `configured.nixCache.enable`, the client side |
| [`.github/workflows/build.yml`](../../../.github/workflows/build.yml) | Which servers are built, and hey-computer's Android app |
| [`.github/workflows/workstations.yml`](../../../.github/workflows/workstations.yml) | Which workstations are built, and on which runner |
| [`.github/workflows/flake-update.yml`](../../../.github/workflows/flake-update.yml) | The nightly update of `flake.lock` |
| [`.github/workflows/build-host.yml`](../../../.github/workflows/build-host.yml) | The job itself, called by all of them |
| [`.github/workflows/build-yannix.yml`](../../../.github/workflows/build-yannix.yml) | The same for [yannix](#yannix), called from its own repository |
| [`ci/`](../../../ci) | The scripts these jobs run |

The packages are in the private bucket `nix-cache` on Cloudflare R2, which does not charge for downloads. niks3 checks the password and then answers with a link to R2 that is valid for 15 minutes. Whoever has such a link can download that one file without the password.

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

A small change runs on a server about a minute after the push (64 s on nixner, 85 s on brainix, measured on 2026-12-25), a new version of hey-computer in under five. hey-computer is a flake input: to deploy a new version right away, run `nix flake update hey-computer` here, commit and push. A push to its own repository starts nothing, but the [nightly update](#nightly-update-of-the-flake-inputs) picks up whatever is on its `master`.

1. `build` evaluates the host (`ci/evaluate-host.sh`). If the cache has the closure already (a change to the docs, say), it only moves the pin.
2. Otherwise it builds. Every finished derivation is uploaded right away, so a failed or cancelled run is not wasted.
3. The pin named after the host keeps its current closure from being garbage collected. The pins `<host>-hey-computer[-server]-deps` do the same for the compiled dependencies of hey-computer: they speed up its build, but no host refers to them.
4. For every host, `advance` adds a commit to `deploy-<host>`: the commit from `main` plus the file `.comin/<host>` with the store path of the finished system. On the servers, `comin` looks at that branch every 15 seconds. Our fork [`m4r1vs/comin`](https://github.com/m4r1vs/comin) downloads exactly that path, so the server does not evaluate anything, and it cannot start compiling either. It retries a failed download every 30 seconds. An older commit never replaces a newer one, unless `main` itself was rewritten.

Servers finish a running build and continue with the newest commit. Workstations start over with it.

**nixbook** is different: darwin-shims compiles with the local Xcode and macOS ties its permissions to that build, so it is always built on nixbook. CI builds everything that does not contain it (`ci/nixbook-packages.sh`). It starts with what the cache lacks, so `rebuild` can use those packages before the job is done: the rest of the job only downloads all other packages to renew the pin.

**kubenix** is not part of this: CI does not build it, its nodes do not use the cache, and `comin` there follows `main` and builds on the node.

### Nightly update of the flake inputs

`flake-update.yml` runs at 00:23 UTC (GitHub may start it later) and updates `flake.lock` on a temporary branch. All hosts are built from that commit. Only if every one succeeds does it move to `main`, and the usual workflows deploy it: everything is in the cache by then. So an update that does not build never reaches `main` this way; GitHub sends an email and the next night tries again. If `main` got other commits in the meantime, the update goes on top of them. If those changed the inputs, it is dropped until the next night.

The temporary branch is built by the workflow of `main`, which is why niks3 accepts the uploads. The systems get no pins until they are on `main`, so the pins always keep what the hosts run.

All inputs are updated, our own projects included: what is on `master` of hey-computer or npu-dictate goes live the next night. Leave a commit off that branch if it must not be deployed yet.

Start it by hand with `gh workflow run flake-update.yml`.

### Auto-upgrade of the workstations

worknix and desknix evaluate and build nothing (`services.configured.auto-upgrade.prebuilt` in [`auto-upgrade.nix`](../../auto-upgrade.nix)). Once a day (it checks hourly until it succeeds, on AC power and with an unlocked session) they

1. fetch `main` and `deploy-<host>`. They only go on if the system there was built from the newest commit of `main`, since an older one could undo a manual `rebuild`.
2. fast-forward the checkout, keeping local edits. With commits that are not pushed or another branch checked out, they leave everything alone and wait, for as long as that lasts and without a notification.
3. start `auto-upgrade-boot.service`, which reads the branch itself as root, downloads the system, and installs it for the next boot.
4. show a notification with a button to switch right away.

nixbook does the same first two steps (a launchd agent, also only on AC power, log in `~/Library/Logs/auto-upgrade.log`). `deploy-nixbook` does not name a system there, only the packages CI could build, and tells it that they are in the cache. It then builds the commit of `main` itself, which leaves little more than darwin-shims to compile. macOS cannot install a system for the next boot, so nothing changes until "Switch" in the notification opens a terminal with `rebuild`, which asks for Touch ID. Without an answer it offers the update again the next day.

If CI has had no system for the newest commit for over a day, a notification says so once. Run `auto-upgrade` in a terminal to upgrade right away, or to see why there is nothing to install.

Hosts without `prebuilt` (nixpad, virtnix) still update `flake.lock` and build on their own.

### yannix

The configuration of yannix is in the private repository `tjarkosharko/linuxpad`. Its workflow calls our `build-yannix.yml` on every push and on Sunday morning. The weekly run first updates `flake.lock` to our `main`. It publishes the update only after the system was built and uploaded, then moves `deploy-yannix` in that repository, which the laptop follows like worknix does. The runs use the free minutes of that account (public repositories are free, private ones are not), on runners with 2 CPUs, 8 GB of memory and a small disk.

Its login `yannix` can read the whole cache. Tjark can read the password, because it is a secret of his repository (`NIX_CACHE_READ_PASSWORD`) and in `host/nix-cache-netrc.age` there. To revoke it, empty `secrets/nix-cache-htpasswd-yannix.age` and remove the rule for `tjarkosharko/linuxpad` in `hosts/nixner/nix-cache.nix`.

Root on the laptop fetches the private repository with the SSH host key, which is a read-only deploy key there.

### What makes the build job fast

- Steps that do not depend on each other run at the same time (`background: true` in `build-host.yml`). actionlint does not know this syntax yet, `.github/actionlint.yaml` silences it.
- The closure of the last build is downloaded during the evaluation (`ci/prefetch.sh`), except on nixbook. Workstations skip it after a change of `flake.lock`, which may replace most of it.
- hey-computer's Android app is built on a runner of its own (`hey-computer-android` in `build.yml`). The job of brainix compiles the server in the meantime, then waits until the app is in the cache. After 15 minutes it builds the app itself. If the app did not change, its job only moves the pin.
- The flake inputs come from GitHub's cache (`ci/flake-inputs.sh`), one entry per host and `flake.lock`. Nix does not check them against `flake.lock` again, so they are only used if our Nix cache has their hash, which only a build of `main` can upload. The pins `flake-inputs-<host>` keep those hashes.
- Nothing is deleted from the runner. Workstations get a compressed volume of 75 GiB for `/nix`. If one outgrows it, replace `hatchet-protocol: holster` with `witness-carnage: true`, which frees more but takes one to two minutes.

All of it only saves time. To start over with the flake inputs, delete the entries with `gh cache delete`; the next run fetches them again.

## Why this setup

- **GitHub's runners** are free because this repository is public. If it became private, or a workstation outgrew them (6 hours, 75 GiB for `/nix`, or about 120 GB with `witness-carnage`), a build server of our own would be the next choice.
- **niks3** lets CI upload without a stored key, keeps the pinned closure of every host through garbage collection and redirects downloads to the bucket. Most of it is written by one developer. That is acceptable because nothing in the cache is irreplaceable.
- **Cloudflare R2** instead of Google Cloud Storage: one run of all hosts downloaded almost 9 GiB through nixner, which would have cost about $20 a month. R2 only charges for storage, about $0.02 per GB and month.
- **Not chosen:** Attic (cannot pin closures), Cachix (deletes what was used least recently), a bucket without a cache server (we would have to write the garbage collection and keep the upload and signing keys at GitHub), a rented build server (dearer, one more machine, no macOS).

## Operations

### Deploy a server without CI

Only when GitHub Actions or the cache is down:

```bash
git push --force origin main:deploy-nixner
```

Without the file `.comin/<host>`, `comin` evaluates the flake on the server, downloads what the cache has and builds the rest there. brainix has 2 vCPUs, so do [the closure push](./BRAINIX.md#closure-push-without-ci) instead. The next run of CI takes the branch over again.

### Add a host

Add its host key to `nix-cache-netrc.age` in `secrets/secrets.nix` and rekey, set `configured.nixCache.enable = true`, and add it to the matrix in `build.yml` (server) or `workstations.yml`.

### Inspect

```bash
ssh nixner 'systemctl status niks3 niks3-gc.timer; journalctl -u niks3 -n 50 --no-pager'
ssh nixner 'curl -s http://127.0.0.1:5751/api/cache-stats'
ssh nixner 'sudo systemctl start nix-cache-size-check; journalctl -u nix-cache-size-check -n 2 -o cat'   # size and object count
```

### Pins

The hosts have a pin each, and so do `hey-computer-android`, `flake-inputs-<host>` and `<host>-hey-computer[-server]-deps` (see above). To list them, as root on nixner:

```bash
export NIKS3_SERVER_URL=https://nix-cache.niveri.dev
niks3=$(systemctl cat niks3-gc | grep -o '/nix/store/[^ ]*/bin/niks3' | head -1)
"$niks3" pins list --auth-token-path /run/agenix/nix-cache-api-token
```

### The bucket grows too large

Unpinned closures are removed after 7 days (`niks3-gc`, daily at 05:15). Lower `services.niks3.gc.olderThan`. `nix-cache-size-check` runs daily and raises an alert above 150 GiB.

### Start over

The database on nixner says what the bucket holds, so the two are only valid together. If one is lost, empty both. Nothing in them is worth a backup:

```bash
ssh nixner 'sudo systemctl stop niks3.socket niks3 && sudo -u postgres dropdb niks3 && sudo -u postgres createdb -O niks3 niks3'
# Empty the bucket nix-cache in the Cloudflare dashboard (R2), then:
ssh nixner 'sudo systemctl start niks3.socket niks3'
gh workflow run build.yml
gh workflow run workstations.yml
```

Hosts remember for up to 30 days what the cache had, so remove `/root/.cache/nix/binary-cache-v*.sqlite*` on them. Also delete the `nix-inputs-*` entries (`gh cache list`, `gh cache delete`): their hashes are gone, so CI would ignore them until `flake.lock` changes.

### Set up the bucket

`wrangler`, Cloudflare's CLI, is in the dev shell:

```bash
nix develop -c wrangler login --use-keyring --scopes account:read user:read workers:write
nix develop -c wrangler r2 bucket create nix-cache --location weur
```

Then create the key (see Rotate credentials) and set `services.niks3.s3.endpoint` to `<account id>.r2.cloudflarestorage.com`. That address refused connections for a few minutes on our new account. R2's default rule removes unfinished uploads after 7 days. The bucket stays private: no custom domain, no `r2.dev` address.

### Rotate credentials

- **Storage key:** create an account API token in the Cloudflare dashboard (R2, "Object Read & Write", only the bucket `nix-cache`), encrypt its access key ID and secret access key into `secrets/nix-cache-s3-*.age`, deploy nixner, then delete the old token.
- **Read password:** replace `nix-cache-netrc.age`, `nix-cache-htpasswd.age` and the GitHub secret `NIX_CACHE_READ_PASSWORD` together. Hosts build locally until they have the new one.
- **Signing key:** put the new key first in `signKeyFiles`, add its public key in `hosts/nix-cache.nix` and `build-host.yml`, and drop the old one once every host is deployed.

## Trust

Whoever can push to this repository can put software on every host: `comin` and auto-upgrade install what the `deploy-*` branches name, if our cache has signed it. The same goes for whoever can upload. niks3 accepts uploads only from `build-host.yml` and `build-yannix.yml` on `main` of this repository, and the workflows pin third-party actions to commits. The second one builds what somebody else pushes: it keeps that inside of Nix's sandbox, so a build can only add its own store paths and not replace those of our hosts. That holds as long as no step runs code from the other repository, takes Nix settings or caches from it, or restores a GitHub cache that it can write. Update those pins deliberately. Hosts get a read-only password; the API token of niks3 has admin rights and stays on nixner.
