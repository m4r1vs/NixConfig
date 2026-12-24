#!/usr/bin/env bash
# Moves deploy-HOST, the branch comin follows on a server, to a commit whose
# closure is in the cache.
set -euo pipefail

host="${1:?usage: advance-deploy-branch.sh HOST COMMIT}"
commit="${2:?}"
branch="deploy-$host"

git fetch --quiet origin "+refs/heads/*:refs/remotes/origin/*"
if ! git merge-base --is-ancestor "$commit" origin/main; then
  echo "$commit is no longer on main, leaving $branch alone"
  exit 0
fi

current=$(git rev-parse --verify --quiet "origin/$branch" || true)
if [ -z "$current" ] || git merge-base --is-ancestor "$current" "$commit"; then
  git push origin "$commit:refs/heads/$branch"
elif git merge-base --is-ancestor "$commit" "$current"; then
  # comin would follow the branch back to the older commit
  echo "$branch is already ahead of $commit"
else
  echo "main was rewritten since $current"
  git push --force-with-lease="$branch:$current" origin "$commit:refs/heads/$branch"
fi
