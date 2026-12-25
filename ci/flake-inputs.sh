#!/usr/bin/env bash
# Keeps the flake inputs that Nix fetched for a host in DIR, which GitHub
# caches between runs. Nix would otherwise get them one after the other, which
# takes longer than the evaluation itself.
#
# Nix compares an input with flake.lock when it fetches it, but trusts what it
# finds in its own cache. So `save` also uploads the hash of DIR/inputs.tar to
# our Nix cache, where only builds of main can put it, and `load` ignores a file
# whose hash is not there. Without the file, Nix fetches everything again.
set -euo pipefail

usage="usage: flake-inputs.sh load|save DIR HOST"
action="${1:?$usage}"
dir="${2:?$usage}"
name="flake-inputs-${3:?$usage}"
cache="${NIKS3_SERVER_URL:?}"
nix_cache="$HOME/.cache/nix"
# Nix never removes old inputs from its cache. Above this many MB, the next
# update of flake.lock starts with an empty one.
max_size=600

# Whether our Nix cache has the hash of DIR/inputs.tar
is_ours() {
  local path
  path=$(cat "$dir/hash-path") || return 1
  [[ "$path" =~ ^/nix/store/[a-z0-9]{32}-$name$ ]] || return 1
  nix-store --realise --option substituters "$cache" "$path" >/dev/null || return 1
  [ "$(cat "$path")" = "$(nix hash file "$dir/inputs.tar")" ]
}

case "$action" in
  load)
    if [ ! -f "$dir/inputs.tar" ]; then
      echo "Nothing cached"
    elif [ "${EXACT:-}" != true ] && [ "$(du -m "$dir/inputs.tar" | cut -f1)" -gt "$max_size" ]; then
      echo "The cached flake inputs have grown too large, starting over"
    elif ! is_ours; then
      echo "::warning::The cached flake inputs are not confirmed by our Nix cache, fetching them again"
    else
      mkdir -p "$nix_cache"
      tar -xf "$dir/inputs.tar" -C "$nix_cache"
    fi
    ;;
  save)
    if [ "${GITHUB_REF:-}" != refs/heads/main ]; then
      echo "Not on main, so load would not accept them"
      exit 0
    fi
    rm -rf "$dir"
    mkdir -p "$dir"
    (cd "$nix_cache" && tar -cf "$dir/inputs.tar" fetcher-cache-v*.sqlite* tarball-cache-v*)
    tmp=$(mktemp -d)
    trap 'rm -rf "$tmp"' EXIT
    nix hash file "$dir/inputs.tar" >"$tmp/$name"
    path=$(nix-store --add "$tmp/$name")
    "${NIKS3_BIN_DIR:?}/niks3" push --auth-token-script "${NIKS3_TOKEN_SCRIPT:?}" --pin "$name" "$path"
    echo "$path" >"$dir/hash-path"
    echo "saved=true" >>"${GITHUB_OUTPUT:-/dev/stdout}"
    ;;
  *)
    echo "$usage" >&2
    exit 1
    ;;
esac
