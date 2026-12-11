#!/usr/bin/env bash
# restore-test.sh - prove the newest backup can actually be restored.
# Restores into a throwaway folder (never touches live data), checks the checksum,
# runs integrity_check, and compares row counts with the live database.
#
# Usage: sudo -u vpslab bash -c 'set -a; . /etc/vps-lab/app.env; /opt/vps-lab/bin/restore-test.sh'
set -euo pipefail

DATA_DIR="${DATA_DIR:?}"; BACKUP_DIR="${BACKUP_DIR:?}"
LATEST="$(ls -1t "$BACKUP_DIR"/app-*.db.gz 2>/dev/null | head -1)"
[ -n "$LATEST" ] || { echo "no backups found in $BACKUP_DIR"; exit 1; }

TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
echo "restore-test: using $LATEST"
(cd "$BACKUP_DIR" && sha256sum -c "$(basename "$LATEST").sha256")
gunzip -c "$LATEST" > "$TMP/restored.db"

python3 - "$TMP/restored.db" "$DATA_DIR/app.db" <<'PY'
import sqlite3, sys
r = sqlite3.connect(sys.argv[1]); live = sqlite3.connect(sys.argv[2])
ok = r.execute("pragma integrity_check").fetchone()[0]
rb = r.execute("select count(*) from records").fetchone()[0]
rl = live.execute("select count(*) from records").fetchone()[0]
print(f"restore-test: integrity={ok} backup_rows={rb} live_rows={rl}")
if ok != "ok" or rb == 0 or rb > rl:
    sys.exit("RESTORE TEST FAILED")
print("RESTORE TEST PASSED (live may have more rows than the backup - that's normal)")
PY
