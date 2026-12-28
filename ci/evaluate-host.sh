#!/usr/bin/env bash
# Evaluates a host, or the package hey-computer-android, and prints what the next steps need: `drv` (the derivation
# to build) and `system` (its store path). Run by .github/workflows/build-host.yml
# while niks3-action is still being set up.
set -euo pipefail

host="${1:?usage: evaluate-host.sh HOST}"
output="${GITHUB_OUTPUT:-/dev/null}"

# The default heap makes the garbage collector take a quarter of the time
export GC_INITIAL_HEAP_SIZE="${GC_INITIAL_HEAP_SIZE:-3G}"

# All in one evaluation, since every further one starts from scratch
# shellcheck disable=SC2016 # Nix expands these
apply='host: let
  inherit (host.config) nix system;
in {
  drv = system.build.toplevel.drvPath;
  out = system.build.toplevel.outPath;
  shims = host.pkgs.darwin-shims.drvPath or null;
  # Taken from the host itself, so that this knows the same caches
  settings = "
    extra-substituters = ${toString nix.settings.substituters}
    extra-trusted-public-keys = ${toString nix.settings.trusted-public-keys}
  ";
}'

case "$host" in
  nixbook) config=".#darwinConfigurations.$host" ;;
  hey-computer-android)
    config=".#packages.x86_64-linux.$host"
    apply='package: {
  drv = package.drvPath;
  out = package.outPath;
  settings = "";
}'
    ;;
  *) config=".#nixosConfigurations.$host" ;;
esac

evaluate() {
  nix eval --json --no-eval-cache "$@" "$config" --apply "$apply"
}

# Without substitutes, because Nix would ask every cache for each flake input
# before it looks at what flake-inputs.sh has restored. A host that needs a
# build during its evaluation would compile everything for that, so it fails
# here and gets the normal evaluation.
if ! result=$(evaluate --option substitute false --option allow-import-from-derivation false); then
  echo "Trying again with substitutes" >&2
  result=$(evaluate)
fi

# FIXED_CACHES: a host of another repository must not add a cache. What came from
# there would be uploaded to ours, which signs it for all hosts.
if [ -n "${GITHUB_ACTIONS:-}" ] && [ -z "${FIXED_CACHES:-}" ]; then
  mkdir -p ~/.config/nix
  jq -r .settings <<<"$result" | sed 's/^ *//' | tee -a ~/.config/nix/nix.conf
fi

drv=$(jq -r .drv <<<"$result")
out=$(jq -r .out <<<"$result")
if [ "$host" = nixbook ]; then
  drv=$(ci/nixbook-packages.sh "$drv" "$(jq -r .shims <<<"$result")")
  out=$(nix-store --query --outputs "$drv")
fi
printf 'drv=%s\nsystem=%s\n' "$drv" "$out" | tee -a "$output"
