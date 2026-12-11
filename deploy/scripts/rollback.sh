#!/usr/bin/env bash
# rollback.sh - point "current" back at an earlier release.
#
# Usage (as root):
#   /opt/vps-lab/bin/rollback.sh            # go back one release
#   /opt/vps-lab/bin/rollback.sh --list     # show releases, newest first
#   /opt/vps-lab/bin/rollback.sh 20261211-0315xx   # go to a specific release
set -euo pipefail

BASE=/opt/vps-lab
[ "$(id -u)" -eq 0 ] || { echo "run as root (sudo)"; exit 1; }

CUR="$(readlink -f "$BASE/current")"
mapfile -t RELS < <(ls -1d "$BASE"/releases/*/ | sed "s:/\$::" | sort -r)

if [ "${1:-}" = "--list" ]; then
  for r in "${RELS[@]}"; do
    [ "$r" = "$CUR" ] && echo "* $(basename "$r")  (current)" || echo "  $(basename "$r")"
  done
  exit 0
fi

if [ -n "${1:-}" ]; then
  TARGET="$BASE/releases/$1"
else
  TARGET=""
  for i in "${!RELS[@]}"; do
    if [ "${RELS[$i]}" = "$CUR" ]; then TARGET="${RELS[$((i + 1))]:-}"; break; fi
  done
fi

[ -n "$TARGET" ] && [ -d "$TARGET" ] || { echo "no earlier release to roll back to"; exit 1; }

ln -sfn "$TARGET" "$BASE/current.tmp"
mv -T "$BASE/current.tmp" "$BASE/current"
echo "$(date -Is) rollback $CUR -> $TARGET" >> /var/log/vps-lab-deploys.log
echo "ROLLED BACK: $(basename "$CUR") -> $(basename "$TARGET")"
