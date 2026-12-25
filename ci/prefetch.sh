#!/usr/bin/env bash
# Downloads the closure of the last build, which build-host.sh pinned, while
# the host is still evaluated: most of it is usually needed again. Only ever
# saves time, `nix build` downloads whatever is missing.
set -euo pipefail

host="${1:?usage: prefetch.sh HOST}"

path=$(curl -fsS --max-time 10 --netrc-file /etc/nix/netrc "${NIKS3_SERVER_URL:?}/pins/$host")
if [[ "$path" != /nix/store/* ]]; then
  echo "not a store path: $path" >&2
  exit 1
fi
nix-store --realise --keep-going "$path"
