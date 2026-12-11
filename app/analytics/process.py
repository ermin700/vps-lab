#!/usr/bin/env python3
"""Processor: loads collector batch files (any source) into SQLite, then moves them to processed/.

Shared backbone for all collectors. Safe to re-run:
  - a batch file already loaded is skipped (batches table)
  - a record already seen for that source is not duplicated (UNIQUE(source, record_id))
  - each batch loads in one transaction, so a crash never leaves half a batch

Config (environment):
  DATA_DIR - same data folder the collectors use. Defaults to ../data.
"""
import json
import os
import shutil
import sqlite3
import sys
from pathlib import Path

APP_ROOT = Path(__file__).resolve().parent.parent
DATA_DIR = Path(os.environ.get("DATA_DIR", APP_ROOT / "data"))
DB_PATH = DATA_DIR / "app.db"

SCHEMA = """
CREATE TABLE IF NOT EXISTS batches (
    file_name    TEXT PRIMARY KEY,
    source       TEXT NOT NULL,
    collected_at TEXT NOT NULL,
    item_count   INTEGER NOT NULL,
    loaded_at    TEXT NOT NULL DEFAULT (datetime('now'))
);
CREATE TABLE IF NOT EXISTS records (
    source        TEXT NOT NULL,
    record_id     TEXT NOT NULL,
    title         TEXT NOT NULL,
    record_date   TEXT NOT NULL,
    first_seen_at TEXT NOT NULL,
    last_seen_at  TEXT NOT NULL,
    PRIMARY KEY (source, record_id)
);
"""


def main() -> int:
    incoming = DATA_DIR / "incoming"
    processed = DATA_DIR / "processed"
    incoming.mkdir(parents=True, exist_ok=True)
    processed.mkdir(parents=True, exist_ok=True)

    conn = sqlite3.connect(DB_PATH)
    conn.execute("PRAGMA journal_mode=WAL")
    conn.executescript(SCHEMA)

    loaded = skipped = new_records = 0
    for f in sorted(incoming.glob("batch-*.json")):
        if conn.execute("SELECT 1 FROM batches WHERE file_name=?", (f.name,)).fetchone():
            skipped += 1
        else:
            b = json.loads(f.read_text())
            with conn:  # one transaction per batch
                conn.execute(
                    "INSERT INTO batches(file_name, source, collected_at, item_count) VALUES (?,?,?,?)",
                    (f.name, b["source"], b["collected_at"], len(b["items"])),
                )
                before = conn.total_changes
                conn.executemany(
                    """INSERT INTO records(source, record_id, title, record_date, first_seen_at, last_seen_at)
                       VALUES (?,?,?,?,?,?)
                       ON CONFLICT(source, record_id) DO UPDATE SET
                         title=excluded.title, last_seen_at=excluded.last_seen_at""",
                    [(b["source"], i["id"], i["title"], i["date"], b["collected_at"], b["collected_at"]) for i in b["items"]],
                )
                new_records += conn.total_changes - before
            loaded += 1
        shutil.move(str(f), processed / f.name)

    per_source = conn.execute("SELECT source, COUNT(*) FROM records GROUP BY source ORDER BY source").fetchall()
    conn.close()
    summary = ", ".join(f"{s}={n}" for s, n in per_source) or "empty"
    print(f"processor: loaded {loaded} batch(es), skipped {skipped}; records by source: {summary}")
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main())
    except Exception as e:
        print(f"processor: FAILED - {e}", file=sys.stderr)
        sys.exit(1)
