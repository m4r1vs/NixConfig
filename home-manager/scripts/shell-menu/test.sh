#!/usr/bin/env bash
# Tests of the menus in Python, where they cannot reach the session, the tablet or the radio: test.sh [NAME]…
# from the devShell of the shell (pkgs/menus/shell), which has python3 and bubblewrap
set -euo pipefail
here=$(cd "$(dirname "$(readlink -f "$0")")" && pwd)
scripts=$(dirname "$here")
bad=0
for name in "${@:-shell-menu rofi-airdrop rofi-remarkable remarkable-ctl}"; do
  # shellcheck disable=SC2086
  for part in $name; do
    echo "== $part"
    (cd "$scripts/$part" && "$scripts/../../pkgs/menus/test/isolated.sh" --bind "$scripts" \
      env PYTHONDONTWRITEBYTECODE=1 PYTHONPATH="$here" python3 -W ignore::ResourceWarning -m unittest) || bad=1
  done
done
exit "$bad"
