#!/usr/bin/env bash
# backup.sh - consistent SQLite backup, verified, compressed, optionally copied to Cloudflare R2.
# Runs as the vpslab user from vpslab-backup.timer.
#
# Settings come from /etc/vps-lab/app.env:
#   DATA_DIR       live data folder (app.db lives here)
#   BACKUP_DIR     where local backups go
#   BACKUP_KEEP    how many local backups to keep (default 14)
#   RCLONE_REMOTE  optional, e.g. r2:vps-lab-backups  (leave empty to skip the offsite copy)
set -euo pipefail

DATA_DIR="${DATA_DIR:?DATA_DIR not set}"
BACKUP_DIR="${BACKUP_DIR:?BACKUP_DIR not set}"
KEEP="${BACKUP_KEEP:-14}"
STAMP="$(date +%Y%m%d-%H%M%S)"
OUT="$BACKUP_DIR/app-$STAMP.db"

mkdir -p "$BACKUP_DIR"

# SQLite's online backup API: safe while the app is writing (a plain cp is not).
python3 - "$DATA_DIR/app.db" "$OUT" <<'PY'
import sqlite3, sys
src, dst = sys.argv[1], sys.argv[2]
with sqlite3.connect(src) as s, sqlite3.connect(dst) as d:
    s.backup(d)
    ok = d.execute("pragma integrity_check").fetchone()[0]
    rows = d.execute("select count(*) from records").fetchone()[0]
print(f"backup: {dst} integrity={ok} rows={rows}")
if ok != "ok":
    sys.exit("backup: integrity check FAILED")
PY

gzip -9 "$OUT"
sha256sum "$OUT.gz" > "$OUT.gz.sha256"

if [ -n "${RCLONE_REMOTE:-}" ]; then
  rclone copy "$OUT.gz" "$RCLONE_REMOTE/"
  rclone copy "$OUT.gz.sha256" "$RCLONE_REMOTE/"
  echo "backup: copied to $RCLONE_REMOTE"
fi

ls -1t "$BACKUP_DIR"/app-*.db.gz | tail -n +$((KEEP + 1)) | while read -r old; do
  rm -f "$old" "$old.sha256"
done
echo "backup: done ($OUT.gz)"
