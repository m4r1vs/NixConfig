#!/usr/bin/env bash
# Lets HOST install SYSTEM, which CI has built from COMMIT and uploaded to our
# cache: adds a commit to deploy-HOST that is COMMIT plus the file .comin/HOST
# with the store path. comin on the servers downloads that instead of evaluating
# the flake (our fork, github.com/m4r1vs/comin), and so does auto-upgrade on the
# workstations (nixos-modules/auto-upgrade.nix).
set -euo pipefail

host="${1:?usage: advance-deploy-branch.sh HOST COMMIT SYSTEM}"
commit="${2:?}"
system="${3:?}"
branch="deploy-$host"

if [[ ! "$system" =~ ^/nix/store/[0-9a-z]{32}-[^/[:space:]]+$ ]]; then
  echo "not a store path: $system" >&2
  exit 1
fi

git fetch --quiet origin "+refs/heads/main:refs/remotes/origin/main"
if ! git merge-base --is-ancestor "$commit" origin/main; then
  echo "$commit is no longer on main, leaving $branch alone"
  exit 0
fi

# COMMIT comes first, so that the diff shows just the file. The old head as the
# second parent makes every update a fast-forward.
parents=(-p "$commit")
if git fetch --quiet origin "+refs/heads/$branch:refs/remotes/origin/$branch" 2>/dev/null; then
  head=$(git rev-parse "origin/$branch")
  if deployed_system=$(git show "$head:.comin/$host" 2>/dev/null); then
    deployed_commit=$(git rev-parse "$head^1")
  else
    # Somebody pushed main here by hand
    deployed_system=""
    deployed_commit="$head"
  fi
  if [ "$deployed_commit" = "$commit" ] && [ "$deployed_system" = "$system" ]; then
    echo "$branch already deploys $system"
    exit 0
  elif [ "$deployed_commit" != "$commit" ] && git merge-base --is-ancestor "$commit" "$deployed_commit"; then
    # comin would go back to the older commit
    echo "$branch is already ahead of $commit"
    exit 0
  fi
  parents+=(-p "$head")
fi

file=$(printf '%s\n' "$system" | git hash-object -w --stdin)
dir=$(printf '100644 blob %s\t%s\n' "$file" "$host" | git mktree)
tree=$({
  git ls-tree "$commit"
  printf '040000 tree %s\t.comin\n' "$dir"
} | git mktree --missing)

export GIT_AUTHOR_NAME="github-actions[bot]" GIT_COMMITTER_NAME="github-actions[bot]"
export GIT_AUTHOR_EMAIL="41898282+github-actions[bot]@users.noreply.github.com"
export GIT_COMMITTER_EMAIL="$GIT_AUTHOR_EMAIL"
new=$(git log -1 --format="%s%n%nDeploys %H" "$commit" | git commit-tree "$tree" "${parents[@]}")
git push --quiet origin "$new:refs/heads/$branch"
echo "$branch now deploys $system"
