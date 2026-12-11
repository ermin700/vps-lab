#!/usr/bin/env bash
# Smoke test: the whole pipeline against synthetic fixtures, in a throwaway folder, on a private port.
# Runs in GitHub Actions before any release, and again on the server inside deploy.sh.
# Usage (from the app folder): bash tests/smoke.sh
set -euo pipefail

APP_DIR="$(cd "$(dirname "$0")/.." && pwd)"
TMP="$(mktemp -d)"
PORT="${SMOKE_PORT:-18765}"
export DATA_DIR="$TMP" BASE_URL="http://127.0.0.1:$PORT" SESSION_FILE="$TMP/session/storage-state.json"

python3 -m http.server "$PORT" --bind 127.0.0.1 --directory "$APP_DIR/fixtures" >/dev/null 2>&1 &
SERVER=$!
trap 'kill $SERVER 2>/dev/null; rm -rf "$TMP"' EXIT
for _ in $(seq 1 20); do curl -fs "$BASE_URL/permits.html" >/dev/null && break; sleep 0.25; done

fail() { echo "SMOKE FAIL: $*"; exit 1; }
cd "$APP_DIR"

echo "== 1. login-protected source with NO session must exit 3 (session expired)"
set +e; node collector/collect.js filings; rc=$?; set -e
[ "$rc" = "3" ] || fail "expected exit 3 without a session, got $rc"

echo "== 2. create a session the way refresh-session does (test login on the fixture site)"
mkdir -p "$TMP/session"
LOGIN_URL="$BASE_URL/login.html" OUT="$SESSION_FILE" node collector/refresh-session.js --test-login testuser testpass

echo "== 3. collect every source, twice"
for round in 1 2; do
  for s in permits dockets filings; do node collector/collect.js "$s"; done
  sleep 1
done

echo "== 4. process twice (second run must add nothing)"
python3 analytics/process.py
python3 analytics/process.py

q() { python3 -c "import sqlite3,sys; print(sqlite3.connect(sys.argv[1]).execute(sys.argv[2]).fetchone()[0])" "$TMP/app.db" "$1"; }
[ "$(q 'select count(*) from batches')" = "6" ]  || fail "expected 6 batches"
[ "$(q 'select count(*) from records')" = "12" ] || fail "expected 12 unique records (5 permits + 4 dockets + 3 filings)"
[ "$(q 'pragma integrity_check')" = "ok" ]       || fail "integrity_check"
[ -z "$(ls -A "$TMP/incoming")" ]                 || fail "incoming/ not empty"

echo "SMOKE TEST PASSED: 6 batches, 12 unique records, no duplicates, integrity ok, expired session detected"
