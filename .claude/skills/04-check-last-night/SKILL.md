---
name: 04-check-last-night
description: The morning habit - check whether last night's run succeeded, whatever scheduler ran it. Use when the user says "did the pipeline run," "check last night," "morning check," or first thing in any session while a schedule is live. Read-only; reports and stops.
---

Source: Matt Forrest, SpatialLab pipelines roadmap (https://forrest.nyc/go/spatial-lab/).
Adapted by Pamela Green to run for any area of interest (Rhode Island is the worked example).

# Check Last Night

Orchestration's third primitive is state, and state is only useful if
someone reads it. This is the sixty-second morning habit. Strictly
read-only: it reports; it never fixes.

## Steps

1. Determine which scheduler is live (crontab entry, Prefect serve, or
   both). Here the live scheduler is Prefect: the `nightly-ri` flow,
   scheduled for 2:00 AM America/New_York (`crontab -l` is empty; cron is
   the fallback). Check both if unsure.
2. Run the checks below for whichever applies.
3. Report the verdict in one line first — "last night: GREEN",
   "last night: DEGRADED (ingest failed for fema_nfhl)" or
   "last night: FAILED at the optimize step" — then the evidence.
   If it failed, name the failed step and show its last log lines,
   then STOP. Diagnosis and repair are a separate task the user
   initiates; a morning check that mutates things isn't a check.

## Cron checks

Only if the crontab has the `run_nightly.sh` line (rung one); otherwise
skip them.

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

The flow is `nightly-ri`, scheduled for 2:00 AM America/New_York. The
server may also hold other projects' flows, so always filter by flow name:
an unfiltered `prefect flow-run ls` can show someone else's green run.

```bash
# Newest finished runs of this flow: name, state, expected start, start (UTC), seconds, id
curl -s -X POST http://127.0.0.1:4200/api/flow_runs/filter -H 'Content-Type: application/json' \
  -d '{"flows":{"name":{"any_":["nightly-ri"]}},"flow_runs":{"state":{"type":{"any_":["COMPLETED","FAILED","CRASHED","RUNNING"]}}},"sort":"START_TIME_DESC","limit":5}' \
  | jq -r '.[] | [.name, .state_name, .expected_start_time, .start_time, (.total_run_time|floor|tostring + "s"), .id] | @tsv'

# That run's tasks, in order (ingest, optimize, contract gate, refresh lake, transform)
curl -s -X POST http://127.0.0.1:4200/api/task_runs/filter -H 'Content-Type: application/json' \
  -d '{"flow_runs":{"id":{"any_":["<flow run id>"]}},"sort":"EXPECTED_START_TIME_ASC"}' \
  | jq -r '.[] | [.name, .state_name, (.total_run_time|floor|tostring + "s"), ("attempts=" + (.run_count|tostring))] | @tsv'

# The next scheduled slot (nothing back = the serve process isn't running)
curl -s -X POST http://127.0.0.1:4200/api/flow_runs/filter -H 'Content-Type: application/json' \
  -d '{"flows":{"name":{"any_":["nightly-ri"]}},"flow_runs":{"state":{"type":{"any_":["SCHEDULED"]}}},"sort":"EXPECTED_START_TIME_ASC","limit":1}' \
  | jq -r '.[0].expected_start_time'
```

The expected slot is the most recent 2:00 AM America/New_York: today's if
it is past 2:00 AM, otherwise yesterday's (06:00Z in daylight time, 07:00Z
in winter; the clocks change on Nov 1). The run that counts is the
scheduled one for that slot: its expected start time equals the slot. A run
started by hand has an expected start of when it was started, so it does
not count as last night's run. No such run, no next slot, or the server
unreachable is SILENT, even if a manual run was green.
`scripts/04_pipeline_orchestration.sh check` applies the same rule. A green
run whose `optimize`, `refresh lake` or `transform` shows `attempts=2` is
still GREEN; mention the retry. `ingest` has no task retries: `ingest.sh`
retries only its failed layers itself (25 minutes apart), and says so in the
task log ("Retry 1 of 2 ..."); a green run whose log shows that is still GREEN.

A run whose five tasks all Completed but whose flow state is Failed with a
message starting `DEGRADED:` is the DEGRADED verdict (below): `ingest.sh`
could not land some layers after its retries and ended with
`INGEST PARTIAL: failed layers: <names>`. Read the flow run's state message
and the ingest task log for the layer names, and the bronze log
(`data/bronze/ingest_bronze.log`) for each layer's last good ingest.

Or the UI at http://localhost:4200, filtered to the `nightly-ri` flow.

## The four possible verdicts (always exactly one)

- GREEN: the 2:00 AM `nightly-ri` run started on time and all five tasks
  (ingest, optimize, contract gate, refresh lake, transform) Completed. One
  line, done. A `transform` that skipped because its inputs were unchanged
  still counts as GREEN: `transform.sh` exits 0 and prints "skipped" for each
  transform it did not need to rebuild.
- FAILED: ran, went red at a named task (ingest, optimize, contract gate,
  refresh lake or transform). Evidence attached, no repairs. A red
  `contract gate` means a promise was broken and the lake was not touched. A
  red `transform` means the lake refresh had already completed but a derived
  table was not rebuilt.
- DEGRADED: the run went to the end (all five tasks Completed, the gate was
  green, the lake refreshed) but `ingest` could not land one or more layers
  even after retrying. Those layers' bronze files are the last good ones, so
  their data is stale. Report it as "last night: DEGRADED", then name each
  failed layer with the date of its last good ingest and the last log lines
  of its failure, and STOP. It is never reported as GREEN. The contract gate
  will not catch this soon: freshness limits are in the hundreds of days.
- SILENT: didn't run at all. The scheduler or machine was down — often
  the most important verdict of the four, and the easiest to miss.

## This skill never

- Re-runs, repairs, or touches anything — read-only, always
- Says "fine" without checking the timestamp: stale green is not green
