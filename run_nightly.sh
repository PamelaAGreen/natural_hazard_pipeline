#!/bin/sh
# run_nightly.sh — the whole pipeline, in order, loudly.
# Schedule: cron runs in this machine's LOCAL time. "0 2 * * *" = 2:00 AM
# local (TZ printed in the log header). A server running UTC would fire at 2:00 UTC.
# The contract gate (checks.sh) runs between optimize and refresh;
# transform.sh runs after refresh.
set -e
cd "$(dirname "$0")"

# cron doesn't activate the mgis environment; put its tools first on PATH.
# (Allowed exception to the CLAUDE.md rule about environment prefixes.)
PATH="/Users/pamelagreen/miniforge3/envs/mgis/bin:/usr/bin:/bin:/usr/sbin:/sbin"
export PATH

# Keep the Mac from idle-sleeping until this script exits
caffeinate -i -w $$ &

mkdir -p logs
LOG="logs/run_$(date +%Y%m%d_%H%M).log"

{
  echo "=== nightly run started $(date) ==="
  ./ingest.sh &&
  ./optimize.sh &&
  ./checks.sh &&
  ./refresh_lake.sh &&
  ./transform.sh &&
  echo "=== finished OK $(date) ==="
} >> "$LOG" 2>&1 || {
  echo "=== FAILED $(date) — see above ===" >> "$LOG"
  touch logs/LAST_RUN_FAILED
  exit 1
}
rm -f logs/LAST_RUN_FAILED
