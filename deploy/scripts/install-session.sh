#!/usr/bin/env bash
# install-session.sh - put a freshly saved login session where the collectors read it.
# Called (via sudo) after the owner runs refresh-session on their own computer and uploads the file.
# Usage: sudo /opt/vps-lab/bin/install-session.sh /tmp/storage-state.json
set -euo pipefail

SRC="${1:?usage: install-session.sh <uploaded storage-state.json>}"
DEST_DIR=/var/lib/vps-lab/session
DEST="$DEST_DIR/storage-state.json"

[ "$(id -u)" -eq 0 ] || { echo "run as root (sudo)"; exit 1; }
case "$SRC" in /tmp/*.json|/home/deploy/*.json) ;; *) echo "file must be a .json in /tmp or /home/deploy"; exit 1;; esac
python3 -c "import json,sys; d=json.load(open(sys.argv[1])); assert 'cookies' in d" "$SRC" \
  || { echo "not a Playwright storageState file"; exit 1; }

install -d -o vpslab -g vpslab -m 700 "$DEST_DIR"
install -o vpslab -g vpslab -m 600 "$SRC" "$DEST"   # session = password-equivalent: owner-only
shred -u "$SRC" 2>/dev/null || rm -f "$SRC"
echo "$(date -Is) session refreshed" >> /var/log/vps-lab-deploys.log
echo "SESSION INSTALLED: $DEST (600 vpslab). Next scheduled run will use it."
