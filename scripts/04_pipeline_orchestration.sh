#!/usr/bin/env bash
# 04_pipeline_orchestration.sh
# =============================
# Check on and manage the nightly pipeline without the agent. Script
# version of the 04-check-last-night skill, plus helpers for the cron
# line (rung one). The Prefect flow (rung two) is started by hand; see
# 04_pipeline_orchestration/README.md.
#
# Usage (run from the repo root):
#
#   scripts/04_pipeline_orchestration.sh check
#       Morning check: a one-line verdict (GREEN, FAILED or SILENT), then
#       the evidence: the newest cron log, the failure marker, the last
#       Prefect runs (if the Prefect server is up) and the newest lines
#       of the bronze log. Read-only.
#
#   scripts/04_pipeline_orchestration.sh run
#       Run the whole pipeline once now with ./run_nightly.sh (the cron
#       version, with its dated log and failure marker).
#
#   scripts/04_pipeline_orchestration.sh cron-status
#       Show the current crontab.
#
#   scripts/04_pipeline_orchestration.sh cron-install ["<schedule>"]
#       Add the run_nightly.sh line to the crontab, keeping every other
#       line. Default schedule: "0 1 * * *" (1:00 AM local). Does nothing
#       if the line is already there.
#
#   scripts/04_pipeline_orchestration.sh cron-remove
#       Remove only the run_nightly.sh line, keeping every other line.
#
# Don't schedule cron and Prefect at the same time: both would run the
# same pipeline and compete for the lake's write lock. Prefect is the
# live scheduler now; cron-install is for switching back.

set -euo pipefail

LOG_DIR="logs"
MARKER="${LOG_DIR}/LAST_RUN_FAILED"
BRONZE_LOG="data/bronze/ingest_bronze.log"
RUN_SCRIPT="run_nightly.sh"
PREFECT_API="${PREFECT_API_URL:-http://127.0.0.1:4200/api}"

usage() {
  awk '/^# Usage/{p=1} /^# Don.t schedule/{exit} p' "$0" | sed 's/^# \{0,1\}//' >&2
  exit 1
}

[[ -f "$RUN_SCRIPT" ]] || { echo "Run from the repo root ($RUN_SCRIPT not found)" >&2; exit 1; }
[[ $# -ge 1 ]] || usage
COMMAND="$1"

REPO="$(pwd)"
CRON_LINE_PATH="${REPO}/${RUN_SCRIPT}"

case "$COMMAND" in

  check)
    TODAY=$(date +%Y%m%d)
    NEWEST_LOG=$(ls -t "${LOG_DIR}"/run_*.log 2>/dev/null | head -1 || true)

    # Prefect: is the server up, and what were the last runs?
    PREFECT_UP=no
    if curl -s --max-time 3 "${PREFECT_API}/health" | grep -q true; then
      PREFECT_UP=yes
    fi

    # Verdict
    if [[ -e "$MARKER" ]]; then
      VERDICT="FAILED: ${MARKER} exists (cron run failed; see the newest log)"
    elif [[ -n "$NEWEST_LOG" && "$NEWEST_LOG" == *"run_${TODAY}_"* ]] && tail -1 "$NEWEST_LOG" | grep -q "finished OK"; then
      VERDICT="GREEN: cron run today finished OK"
    elif [[ "$PREFECT_UP" == yes ]]; then
      VERDICT="CHECK PREFECT: no cron run today; see the Prefect runs below"
    else
      VERDICT="SILENT: no cron run today and the Prefect server isn't reachable"
    fi
    echo "$VERDICT"
    echo

    echo "== Newest cron log =="
    if [[ -n "$NEWEST_LOG" ]]; then
      echo "$NEWEST_LOG"
      tail -3 "$NEWEST_LOG"
    else
      echo "none in ${LOG_DIR}/"
    fi
    echo

    echo "== Prefect =="
    if [[ "$PREFECT_UP" == yes ]]; then
      if command -v prefect >/dev/null 2>&1; then
        prefect flow-run ls --limit 3 || echo "(couldn't list runs; open http://127.0.0.1:4200)"
      else
        echo "server is up; open http://127.0.0.1:4200 (prefect CLI not on PATH; activate mgis)"
      fi
    else
      echo "server not reachable at ${PREFECT_API}; is 'prefect server start' running?"
    fi
    echo

    echo "== Newest bronze log lines =="
    if [[ -f "$BRONZE_LOG" ]]; then
      tail -12 "$BRONZE_LOG"
    else
      echo "none ($BRONZE_LOG not found)"
    fi
    ;;

  run)
    exec "./${RUN_SCRIPT}"
    ;;

  cron-status)
    crontab -l 2>/dev/null || echo "(no crontab)"
    ;;

  cron-install)
    SCHEDULE="${2:-0 1 * * *}"
    if crontab -l 2>/dev/null | grep -qF "$CRON_LINE_PATH"; then
      echo "Already installed:"
      crontab -l | grep -F "$CRON_LINE_PATH"
      exit 0
    fi
    echo "Before:"; crontab -l 2>/dev/null || echo "(no crontab)"
    # Keep every existing line and add ours
    (crontab -l 2>/dev/null; echo "${SCHEDULE} ${CRON_LINE_PATH}") | crontab -
    echo "After:"; crontab -l
    echo
    echo "Reminder: stop the Prefect serve process if it's running, so the two don't both run."
    ;;

  cron-remove)
    echo "Before:"; crontab -l 2>/dev/null || echo "(no crontab)"
    # Keep every line except ours (grep -v returns 1 when nothing is left)
    (crontab -l 2>/dev/null | grep -vF "$CRON_LINE_PATH" || true) | crontab -
    echo "After:"; crontab -l 2>/dev/null || echo "(no crontab)"
    ;;

  *)
    usage
    ;;
esac
