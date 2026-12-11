#!/usr/bin/env bash
# deploy.sh - install a new release and switch to it only if the smoke test passes.
#
# Usage (as root):  /opt/vps-lab/bin/deploy.sh /opt/vps-lab/incoming/<folder>
#   <folder> holds a copy of the repo (it must contain app/).
#
# Layout:
#   /opt/vps-lab/releases/<timestamp>   one folder per release (code is owned by root, read-only to the app)
#   /opt/vps-lab/current -> releases/<timestamp>   systemd units always run from here
# Switching "current" is a single atomic rename, so a run never sees half a release.
set -euo pipefail

BASE=/opt/vps-lab
SRC="${1:?usage: deploy.sh <source folder under $BASE/incoming>}"
SRC="$(realpath "$SRC")"
KEEP=5
export PLAYWRIGHT_BROWSERS_PATH="$BASE/ms-playwright"

[ "$(id -u)" -eq 0 ] || { echo "run as root (sudo)"; exit 1; }
case "$SRC" in "$BASE"/incoming/*) ;; *) echo "source must be under $BASE/incoming"; exit 1;; esac
[ -d "$SRC/app" ] || { echo "no app/ folder in $SRC"; exit 1; }

NEW="$BASE/releases/$(date +%Y%m%d-%H%M%S)"
echo "==> creating release $NEW"
mkdir -p "$BASE/releases"
cp -a "$SRC" "$NEW"
chown -R root:root "$NEW"

echo "==> installing dependencies"
cd "$NEW/app"
npm ci --omit=dev --no-audit --no-fund
npx playwright install chromium   # no-op if this browser version is already there

echo "==> smoke test as the service user (synthetic data, throwaway folder)"
if ! sudo -u vpslab env PLAYWRIGHT_BROWSERS_PATH="$PLAYWRIGHT_BROWSERS_PATH" HOME=/tmp bash tests/smoke.sh; then
  echo "!! smoke test FAILED - keeping the current release, removing $NEW"
  rm -rf "$NEW"
  exit 1
fi

PREV="$(readlink -f "$BASE/current" 2>/dev/null || echo none)"
echo "==> switching current: $PREV -> $NEW"
ln -sfn "$NEW" "$BASE/current.tmp"
mv -T "$BASE/current.tmp" "$BASE/current"

echo "==> keeping the newest $KEEP releases"
ls -1d "$BASE"/releases/*/ | sort -r | tail -n +$((KEEP + 1)) | xargs -r rm -rf

rm -rf "$SRC"
echo "$(date -Is) deployed $NEW (previous: $PREV)" >> /var/log/vps-lab-deploys.log
echo "DEPLOY OK: $NEW"
