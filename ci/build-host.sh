#!/usr/bin/env bash
# Builds what evaluate-host.sh found and pins it in our Nix cache. Run by
# .github/workflows/build-host.yml, after niks3-action has set up the cache.
set -euo pipefail

usage="usage: build-host.sh HOST DRV OUT"
host="${1:?$usage}"
drv="${2:?$usage}"
out="${3:?$usage}"
cache="${NIKS3_SERVER_URL:?}"

upload() {
  if [ "${GITHUB_REF:-}" != refs/heads/main ]; then
    echo "Not on main, whose builds are the only ones the cache accepts"
    return
  fi
  local command="$1"
  shift
  # shellcheck disable=SC2086 # `pins create` is two words
  "${NIKS3_BIN_DIR:?}/niks3" $command \
    --auth-token-script "${NIKS3_TOKEN_SCRIPT:?no OIDC token, so nothing could be uploaded}" "$@"
}

# Uploads a closure. The pin NAME keeps it from being garbage collected.
upload_pinned() {
  if [ -n "${CANDIDATE:-}" ]; then
    # Pins stay with what the hosts run. If this gets to main, that run moves them.
    upload push --retry-timeout 5m "$2"
  else
    upload push --retry-timeout 5m --pin "$1" "$2"
  fi
}

move_pin() {
  if [ -z "${CANDIDATE:-}" ]; then
    upload "pins create" "$1" "$2"
  fi
}

in_cache() {
  local hash="${1#/nix/store/}"
  curl -fs --max-time 10 --netrc-file /etc/nix/netrc -o /dev/null "$cache/${hash%%-*}.narinfo"
}

# Derivations that are needed to build this host and whose name matches
derivations() {
  nix-store --query --requisites "$drv" | { grep -E -- "^/nix/store/[a-z0-9]{32}-$1\.drv\$" || true; }
}

# The Android app of hey-computer takes as long to compile as the server, so the
# job hey-computer-android builds it at the same time. Compiles the server
# meanwhile and then waits for the app. If it does not come, this builds it too.
build_beside_android() {
  local app server
  app=$(derivations 'hey-computer-android-release-[0-9.]+')
  server=$(derivations 'hey-computer-server-[0-9.]+')
  if [ -z "$app" ] || [ -z "$server" ]; then
    return
  fi
  app=$(nix-store --query --outputs "$app")
  if in_cache "$app"; then
    return
  fi
  nix build --no-link --print-build-logs "$server^*"
  echo "Waiting for $app"
  until in_cache "$app"; do
    if [ "$SECONDS" -gt 900 ]; then
      echo "::warning::The Android app is not in the cache after 15 minutes, building it here"
      return
    fi
    sleep 3
  done
  echo "The Android app arrived after $SECONDS s"
}

# hey-computer compiles its dependencies in a derivation of their own. No host
# refers to that one, so the cache would delete it after a week and the next
# build would compile all of them again.
pin_dependencies() {
  local deps path name
  derivations 'hey-computer(-server)?-deps-[0-9.]+' | while read -r deps; do
    path=$(nix-store --query --outputs "$deps")
    name=${path#/nix/store/*-}
    name="$host-${name%-*}"
    if in_cache "$path"; then
      move_pin "$name" "$path" </dev/null
    elif [ -e "$path" ]; then
      upload_pinned "$name" "$path" </dev/null
    fi
  done
}

# The cache lists a path only once its whole closure is uploaded
if nix path-info --store "$cache" "$out" >/dev/null 2>&1; then
  echo "Already in the cache, only moving the pin"
  move_pin "$host" "$out"
else
  if [ "$host" = nixbook ]; then
    # First what the cache lacks, for nixbook to have it as soon as possible.
    # The list of all packages needs every one of them here, some 20 GiB.
    missing=$(mktemp)
    # shellcheck disable=SC2016 # The inner shell expands these
    nix-store --query --references "$drv" | grep '\.drv$' |
      cache="$cache" xargs -P 16 -n 1 sh -c '
        for out in $(nix-store --query --outputs "$1"); do
          hash=${out#/nix/store/}
          curl -fs --netrc-file /etc/nix/netrc -o /dev/null "$cache/${hash%%-*}.narinfo" || echo "$1^*"
        done
      ' sh | sort -u >"$missing"
    echo "$(wc -l <"$missing") packages are not in the cache:"
    cat "$missing"
    if [ -s "$missing" ]; then
      xargs nix build --no-link --print-build-logs --keep-going <"$missing"
    fi
    echo "Everything is built, collecting all packages for the pin"
  fi
  if [ "$host" = brainix ] && [ "${GITHUB_REF:-}" = refs/heads/main ]; then
    build_beside_android
  fi
  nix build --no-link --print-build-logs --keep-going "$drv^*"
  upload_pinned "$host" "$out"
fi
pin_dependencies

{
  echo "### $host"
  echo
  echo "\`$out\`"
  echo
  echo '```'
  df -h / /nix 2>/dev/null || df -h /
  echo '```'
} >>"${GITHUB_STEP_SUMMARY:-/dev/stdout}"
