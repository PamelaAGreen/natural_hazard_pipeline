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
#       Morning check: a one-line verdict (GREEN, DEGRADED, FAILED, SILENT
#       or, while it is still going, RUNNING), then the evidence. DEGRADED
#       = every task Completed but ingest could not land some layers (the
#       flow ends Failed with a "DEGRADED:" message); it names them. Prefect: the
#       scheduled run of the flow named in nightly_flow.py (its name, cron
#       string and timezone are read from there) for the most recent slot,
#       its tasks and the next slot. A failed task is named; no scheduled
#       run for the slot, no next slot or no server is SILENT, and a manual
#       run does not count. Cron: the newest log and the failure marker,
#       only if the crontab has the run_nightly.sh line. Then the newest
#       lines of the bronze log. Read-only.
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
#       line. Default schedule: "0 2 * * *" (2:00 AM local). Does nothing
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
    for tool in jq curl python3; do
      command -v "$tool" >/dev/null 2>&1 || { echo "$tool is needed for the morning check (activate mgis)" >&2; exit 1; }
    done

    # The flow's name, cron string and timezone live in nightly_flow.py;
    # read them from there so they are defined once
    FLOW_NAME=$(sed -n 's/.*@flow(name="\([^"]*\)".*/\1/p' nightly_flow.py | head -1)
    CRON_STR=$(sed -n 's/.*Cron("\([^"]*\)".*/\1/p' nightly_flow.py | head -1)
    FLOW_TZ=$(sed -n 's/.*timezone="\([^"]*\)".*/\1/p' nightly_flow.py | head -1)
    [[ -n "$FLOW_NAME" && -n "$CRON_STR" && -n "$FLOW_TZ" ]] \
      || { echo "Could not read the flow name, cron string and timezone from nightly_flow.py" >&2; exit 1; }
    read -r SLOT_MIN SLOT_HOUR _ <<<"$CRON_STR"
    [[ "$SLOT_MIN" =~ ^[0-9]+$ && "$SLOT_HOUR" =~ ^[0-9]+$ ]] \
      || { echo "check understands a fixed daily time like '0 2 * * *', not '${CRON_STR}'" >&2; exit 1; }
    SLOT_LABEL=$(printf '%02d:%02d %s' "$SLOT_HOUR" "$SLOT_MIN" "$FLOW_TZ")

    # The most recent slot at or before now, in UTC (daylight saving aware)
    LAST_SLOT=$(python3 -I - "$FLOW_TZ" "$SLOT_HOUR" "$SLOT_MIN" <<'PY'
import sys, datetime as dt
from zoneinfo import ZoneInfo
tz = ZoneInfo(sys.argv[1]); h, m = int(sys.argv[2]), int(sys.argv[3])
now = dt.datetime.now(tz)
slot = now.replace(hour=h, minute=m, second=0, microsecond=0)
if slot > now:
    slot -= dt.timedelta(days=1)
print(slot.astimezone(dt.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"))
PY
)

    api() { curl -s --max-time 10 -X POST "${PREFECT_API}/$1" -H 'Content-Type: application/json' -d "$2"; }

    # Cron is only checked if the crontab has the run_nightly.sh line
    CRON_INSTALLED=no
    if crontab -l 2>/dev/null | grep -qF "$CRON_LINE_PATH"; then
      CRON_INSTALLED=yes
    fi

    # Prefect: is the server up, and did the scheduled run for the last slot happen?
    PREFECT_UP=no
    if curl -s --max-time 3 "${PREFECT_API}/health" | grep -q true; then
      PREFECT_UP=yes
    fi

    P_VERDICT="n/a"
    RUNS="[]"; TASKS="[]"; NEXT=""; SHOW_ID=""
    if [[ "$PREFECT_UP" == yes ]]; then
      RUNS=$(api flow_runs/filter "{\"flows\":{\"name\":{\"any_\":[\"${FLOW_NAME}\"]}},\"flow_runs\":{\"state\":{\"type\":{\"any_\":[\"COMPLETED\",\"FAILED\",\"CRASHED\",\"RUNNING\"]}}},\"sort\":\"START_TIME_DESC\",\"limit\":5}")
      NEXT=$(api flow_runs/filter "{\"flows\":{\"name\":{\"any_\":[\"${FLOW_NAME}\"]}},\"flow_runs\":{\"state\":{\"type\":{\"any_\":[\"SCHEDULED\"]}}},\"sort\":\"EXPECTED_START_TIME_ASC\",\"limit\":1}" | jq -r '.[0].expected_start_time // empty')
      # The run for the last slot: its expected start is the slot, so a
      # manual run (expected start = when it was started) doesn't count
      SLOT_RUN=$(jq -c --arg slot "${LAST_SLOT:0:19}" '[.[] | select(.expected_start_time[0:19] == $slot)][0] // empty' <<<"$RUNS")
      if [[ -n "$SLOT_RUN" ]]; then
        SHOW_ID=$(jq -r '.id' <<<"$SLOT_RUN")
        R_STATE=$(jq -r '.state_name' <<<"$SLOT_RUN")
        R_START=$(jq -r '.start_time' <<<"$SLOT_RUN")
        TASKS=$(api task_runs/filter "{\"flow_runs\":{\"id\":{\"any_\":[\"${SHOW_ID}\"]}},\"sort\":\"EXPECTED_START_TIME_ASC\"}")
        BAD_TASK=$(jq -r '[.[] | select(.state_name != "Completed")][0].name // empty' <<<"$TASKS")
        RETRIED=$(jq -r '[.[] | select(.run_count > 1) | .name] | join(", ")' <<<"$TASKS")
        # ingest.sh keeps going past failed layers; the flow then runs every
        # task and ends Failed with "DEGRADED: INGEST PARTIAL: failed layers: ..."
        R_MSG=$(jq -r '.state.message // ""' <<<"$SLOT_RUN")
      fi
      if [[ -z "$SLOT_RUN" ]]; then
        P_VERDICT="SILENT: no scheduled ${FLOW_NAME} run for the ${SLOT_LABEL} slot (${LAST_SLOT}); the serve process or the Mac was down"
      elif [[ "$R_STATE" == Failed && -z "$BAD_TASK" && "$R_MSG" == *"DEGRADED:"* ]]; then
        # every task Completed, but some ingest layers failed: name each one
        # with the date of its last good ingest (kept bronze file) from the bronze log
        DEG_LIST=""
        for LAYER in $(sed -n 's/.*failed layers: *//p' <<<"$R_MSG"); do
          GOOD=$(grep -E "^[0-9-]+ [0-9:]+  ${LAYER}  rows=" "$BRONZE_LOG" 2>/dev/null | tail -1 | cut -c1-19)
          DEG_LIST+="${DEG_LIST:+, }${LAYER} (last good ingest ${GOOD:-not in the bronze log})"
        done
        P_VERDICT="DEGRADED: the ${SLOT_LABEL} ${FLOW_NAME} run finished all tasks, but ingest failed for ${DEG_LIST:-an unnamed layer}; bronze kept from earlier runs"
      elif [[ "$R_STATE" == Failed || "$R_STATE" == Crashed ]]; then
        P_VERDICT="FAILED: the ${SLOT_LABEL} ${FLOW_NAME} run ended ${R_STATE}${BAD_TASK:+ at the '${BAD_TASK}' task}"
      elif [[ -z "$NEXT" ]]; then
        P_VERDICT="SILENT: no future ${FLOW_NAME} run is scheduled; the serve process isn't running"
      elif [[ "$R_STATE" == Running ]]; then
        P_VERDICT="RUNNING: the ${SLOT_LABEL} ${FLOW_NAME} run started ${R_START} and is still going"
      else
        P_VERDICT="GREEN: the ${SLOT_LABEL} ${FLOW_NAME} run started ${R_START} and all tasks Completed${RETRIED:+ (needed a retry: ${RETRIED})}"
      fi
    elif [[ "$CRON_INSTALLED" == no ]]; then
      P_VERDICT="SILENT: the Prefect server isn't reachable at ${PREFECT_API} and no cron line is installed"
    fi

    # Cron (rung one), only if installed
    C_VERDICT="n/a"
    NEWEST_LOG=$(ls -t "${LOG_DIR}"/run_*.log 2>/dev/null | head -1 || true)
    if [[ "$CRON_INSTALLED" == yes ]]; then
      TODAY=$(date +%Y%m%d)
      if [[ -e "$MARKER" ]]; then
        C_VERDICT="FAILED: ${MARKER} exists (cron run failed; see the newest log)"
      elif [[ -n "$NEWEST_LOG" && "$NEWEST_LOG" == *"run_${TODAY}_"* ]] && tail -1 "$NEWEST_LOG" | grep -q "finished OK"; then
        C_VERDICT="GREEN: cron run today finished OK"
      else
        C_VERDICT="SILENT: no cron run finished OK today"
      fi
    fi

    # One verdict: the worst of the live schedulers
    VERDICT=""
    for word in FAILED SILENT DEGRADED RUNNING GREEN; do
      for v in "$P_VERDICT" "$C_VERDICT"; do
        if [[ -z "$VERDICT" && "$v" == "$word"* ]]; then VERDICT="$v"; fi
      done
    done
    echo "$VERDICT"
    echo

    echo "== Prefect: ${FLOW_NAME}, scheduled ${SLOT_LABEL} =="
    if [[ "$PREFECT_UP" == yes ]]; then
      echo "slot checked: ${LAST_SLOT}   next scheduled slot: ${NEXT:-none}"
      echo "newest finished runs (name, state, expected start, start, seconds):"
      jq -r '.[] | [.name, .state_name, .expected_start_time, .start_time, (.total_run_time|floor|tostring + "s")] | @tsv' <<<"$RUNS"
      if [[ -n "$SHOW_ID" ]]; then
        echo "tasks of the run for that slot (task, state, seconds, attempts):"
        jq -r '.[] | [.name, .state_name, (.total_run_time|floor|tostring + "s"), ("attempts=" + (.run_count|tostring))] | @tsv' <<<"$TASKS"
      fi
    else
      echo "server not reachable at ${PREFECT_API}; is 'prefect server start' running?"
    fi
    echo

    echo "== Cron =="
    if [[ "$CRON_INSTALLED" == yes ]]; then
      if [[ -n "$NEWEST_LOG" ]]; then
        echo "$NEWEST_LOG"
        tail -3 "$NEWEST_LOG"
      else
        echo "line installed, but no log in ${LOG_DIR}/"
      fi
    else
      echo "no ${RUN_SCRIPT} line in the crontab (Prefect is the live scheduler)"
    fi
    [[ ! -e "$MARKER" ]] || echo "failure marker present: ${MARKER} (from a ${RUN_SCRIPT} run that failed)"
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
    SCHEDULE="${2:-0 2 * * *}"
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
