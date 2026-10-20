---
name: 04-check-last-night
description: The morning habit - check whether last night's run succeeded, whatever scheduler ran it. Use when the user says "did the pipeline run," "check last night," "morning check," or first thing in any session while a schedule is live. Read-only; reports and stops.
---

# Check Last Night

Orchestration's third primitive is state, and state is only useful if
someone reads it. This is the sixty-second morning habit. Strictly
read-only: it reports; it never fixes.

## Steps

1. Determine which scheduler is live (crontab entry, Prefect serve, or
   both). Check both if unsure.
2. Run the checks below for whichever applies.
3. Report the verdict in one line first — "last night: GREEN" or
   "last night: FAILED at the optimize step" — then the evidence.
   If it failed, name the failed step and show its last log lines,
   then STOP. Diagnosis and repair are a separate task the user
   initiates; a morning check that mutates things isn't a check.

## Cron checks

```bash
ls -la logs/LAST_RUN_FAILED 2>/dev/null && echo "FAILED" || echo "no failure marker"
ls -t logs/run_*.log | head -1          # newest log
tail -20 "$(ls -t logs/run_*.log | head -1)"
```

Also confirm the newest log is actually from last night — a missing
run (laptop asleep, cron not firing) looks like silence, not failure,
and silence needs calling out explicitly: "no run happened" is a
worse verdict than "run failed."

## Prefect checks

```bash
prefect flow-run ls --limit 5
```

Or the UI at http://localhost:4200 — last runs, states, durations.
Same silence rule: if the newest run is older than the schedule says
it should be, the serve process or the machine was down. Say so.

## The three possible verdicts (always exactly one)

- GREEN: ran on time, finished clean. One line, done.
- FAILED: ran, went red at a named step. Evidence attached, no repairs.
- SILENT: didn't run at all. The scheduler or machine was down — often
  the most important verdict of the three, and the easiest to miss.

## This skill never

- Re-runs, repairs, or touches anything — read-only, always
- Says "fine" without checking the timestamp: stale green is not green
