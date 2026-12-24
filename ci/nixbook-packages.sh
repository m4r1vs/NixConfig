#!/usr/bin/env bash
# Prints a derivation that references every package of nixbook which has to be
# built, except for darwin-shims and what contains it (such as the system).
#
# darwin-shims compiles with the Xcode of the machine and comes out different
# every time, while macOS ties its permissions to the build it knows. So it is
# always built on nixbook itself, and CI can only prepare the rest.
set -euo pipefail

flake="${1:-.}"
# Further arguments go to every nix command, e.g. `--store DIR` to try this
# locally. Never empty, which the bash 3.2 of macOS would call unbound.
nix_args=(--option warn-dirty false "${@:2}")
config="$flake#darwinConfigurations.nixbook"

system=$(nix eval "${nix_args[@]}" --raw "$config.system.drvPath")
shims=$(nix eval "${nix_args[@]}" --raw "$config.pkgs.darwin-shims.drvPath")
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

# What the public caches lack. Our own cache is left out on purpose: the result
# must not depend on what an earlier run uploaded.
nix build "${nix_args[@]}" --dry-run --no-link "$system^*" \
  --option substituters "https://cache.nixos.org https://nix-community.cachix.org" \
  --option extra-substituters "" 2>"$tmp/plan"
sed -n '/will be built:$/,/will be fetched/{s/^ *\(\/nix\/store\/.*\.drv\)$/\1/p;}' "$tmp/plan" | sort -u >"$tmp/build"
if ! grep -qxF "$shims" "$tmp/build"; then
  echo "darwin-shims is not among the derivations to build, so the plan cannot be split:" >&2
  head -n 20 "$tmp/plan" >&2
  exit 1
fi

nix-store "${nix_args[@]}" --query --referrers-closure "$shims" | sort -u >"$tmp/local"
comm -23 "$tmp/build" "$tmp/local" >"$tmp/shared"
# Of the shared ones, those that a local build needs directly. Nix gets the
# others only if one of these has to be built.
comm -12 "$tmp/build" "$tmp/local" | xargs nix-store "${nix_args[@]}" --query --references |
  sort -u | comm -12 - "$tmp/shared" >"$tmp/wanted"

echo "$(wc -l <"$tmp/build") to build: $(comm -12 "$tmp/build" "$tmp/local" | wc -l) only on nixbook," \
  "$(wc -l <"$tmp/shared") here for $(wc -l <"$tmp/wanted") packages" >&2

url=$(nix flake metadata "$flake" --json | jq -r .url)
# shellcheck disable=SC2016 # Nix expands these
FLAKE_URL="$url" WANTED="$tmp/wanted" nix eval "${nix_args[@]}" --impure --raw --expr '
  let
    inherit (builtins.getFlake (builtins.getEnv "FLAKE_URL")) darwinConfigurations;
    inherit (darwinConfigurations.nixbook) pkgs;
    inherit (pkgs) lib;
    lines = lib.splitString "\n" (builtins.readFile (builtins.getEnv "WANTED"));
    drvs = map import (lib.filter (line: line != "") lines);
    outputs = drv: map toString drv.all;
  in
    (pkgs.writeText "nixbook-packages" (lib.concatLines (lib.concatMap outputs drvs))).drvPath
'
