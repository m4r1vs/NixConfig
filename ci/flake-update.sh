#!/usr/bin/env bash
# The two ends of .github/workflows/flake-update.yml:
#   create BRANCH   updates flake.lock and pushes that commit to BRANCH, for the
#                   other jobs to build it.
#   publish COMMIT  moves that commit to main after every host has been built
set -euo pipefail

usage="usage: flake-update.sh create BRANCH | publish COMMIT"
action="${1:?$usage}"
target="${2:?$usage}"
output="${GITHUB_OUTPUT:-/dev/stdout}"

export GIT_AUTHOR_NAME="github-actions[bot]" GIT_COMMITTER_NAME="github-actions[bot]"
export GIT_AUTHOR_EMAIL="41898282+github-actions[bot]@users.noreply.github.com"
export GIT_COMMITTER_EMAIL="$GIT_AUTHOR_EMAIL"

case "$action" in
  create)
    nix flake update
    if git diff --quiet -- flake.lock; then
      echo "Every input is current"
      exit 0
    fi
    git commit --quiet --only -m "nix: auto-update" -- flake.lock
    git push --quiet origin "HEAD:refs/heads/$target"
    echo "commit=$(git rev-parse HEAD)" >>"$output"
    ;;
  publish)
    base=$(git rev-parse "$target^")
    for _ in 1 2 3; do
      git fetch --quiet origin "+refs/heads/main:refs/remotes/origin/main"
      if [ "$(git rev-parse origin/main)" = "$base" ]; then
        new="$target"
      elif git diff --quiet "$base" origin/main -- flake.nix flake.lock; then
        # main moved on during the build. Its next run builds the combination.
        git checkout --quiet --detach origin/main
        git checkout --quiet "$target" -- flake.lock
        git commit --quiet -m "nix: auto-update"
        new=$(git rev-parse HEAD)
      else
        echo "::notice::The flake inputs changed on main in the meantime, trying again tomorrow"
        exit 0
      fi
      if git push --quiet origin "$new:refs/heads/main"; then
        echo "published=true" >>"$output"
        exit 0
      fi
    done
    echo "main kept moving, giving up until tomorrow" >&2
    exit 1
    ;;
  *)
    echo "$usage" >&2
    exit 1
    ;;
esac
