#!/usr/bin/env bash
# alert.sh - called by vpslab-alert@.service whenever a vpslab-* unit fails.
# Exit code 3 from a collector = login session expired -> tells the owner exactly what to do.
# Sends a phone push via ntfy.sh if NTFY_TOPIC is set; always logs:  journalctl -t vpslab-alert
set -uo pipefail

ARG="${1:-unknown}"
# Collector instances arrive as "collect-<source>" (an "@" can't be nested in a unit instance name)
case "$ARG" in
  collect-*) UNIT="vpslab-collect@${ARG#collect-}.service" ;;
  *)         UNIT="$ARG" ;;
esac
HOST="$(hostname)"
STATUS="$(systemctl show -p ExecMainStatus --value "$UNIT" 2>/dev/null || echo "?")"
LOG="$(journalctl -u "$UNIT" -n 10 --no-pager -o cat 2>/dev/null || true)"

if [ "$STATUS" = "3" ]; then
  TITLE="Login session expired"
  MSG="$UNIT on $HOST needs a fresh login. Run refresh-session on your computer, then upload it (see the owner guide)."
  TAGS="key"
else
  TITLE="vps-lab job failed"
  MSG="$UNIT failed on $HOST at $(date '+%Y-%m-%d %H:%M') (exit $STATUS)"
  TAGS="warning"
fi

logger -t vpslab-alert "$TITLE: $MSG"

if [ -n "${NTFY_TOPIC:-}" ]; then
  curl -fsS -m 10 -H "Title: $TITLE" -H "Priority: high" -H "Tags: $TAGS" \
    -d "$MSG

$LOG" "https://ntfy.sh/$NTFY_TOPIC" >/dev/null && logger -t vpslab-alert "push sent"
fi
