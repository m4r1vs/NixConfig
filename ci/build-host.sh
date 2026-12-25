#!/usr/bin/env bash
# Builds a host's closure and pins it in our Nix cache. Run by
# .github/workflows/build-host.yml, after niks3-action has set up the cache.
set -euo pipefail

host="${1:?usage: build-host.sh HOST}"
cache="${NIKS3_SERVER_URL:?}"
niks3=("${NIKS3_BIN_DIR:?}/niks3")
auth=(--auth-token-script "${NIKS3_TOKEN_SCRIPT:?no OIDC token, so nothing could be uploaded}")

if [ "$host" = nixbook ]; then
  config=".#darwinConfigurations.$host"
else
  config=".#nixosConfigurations.$host"
fi

echo "::group::Substituters of $host"
# Taken from the host itself, so that this knows the same caches
mkdir -p ~/.config/nix
# shellcheck disable=SC2016 # Nix expands these
nix eval --raw "$config.config.nix.settings" --apply 's: "
  extra-substituters = ${toString s.substituters}
  extra-trusted-public-keys = ${toString s.trusted-public-keys}
"' | sed 's/^ *//' | tee -a ~/.config/nix/nix.conf
echo "::endgroup::"

echo "::group::Evaluate"
if [ "$host" = nixbook ]; then
  drv=$(ci/nixbook-packages.sh .)
else
  drv=$(nix eval --raw "$config.config.system.build.toplevel.drvPath")
fi
out=$(nix-store --query --outputs "$drv")
echo "$out"
echo "system=$out" >>"${GITHUB_OUTPUT:-/dev/null}"
echo "::endgroup::"

# The cache lists a path only once its whole closure is uploaded
if nix path-info --store "$cache" "$out" >/dev/null 2>&1; then
  echo "Already in the cache, only moving the pin"
  "${niks3[@]}" pins create "${auth[@]}" "$host" "$out"
else
  nix build --no-link --print-build-logs --keep-going "$drv^*"
  "${niks3[@]}" push "${auth[@]}" --retry-timeout 5m --pin "$host" "$out"
fi

{
  echo "### $host"
  echo
  echo "\`$out\`"
  echo
  echo '```'
  df -h / /nix 2>/dev/null || df -h /
  echo '```'
} >>"${GITHUB_STEP_SUMMARY:-/dev/stdout}"
