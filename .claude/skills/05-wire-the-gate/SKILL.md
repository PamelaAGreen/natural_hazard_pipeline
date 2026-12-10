---
name: 05-wire-the-gate
description: Insert the contract gate into the nightly run so bad data can never reach the lake - checks.sh added between optimize and refresh in both run_nightly.sh and the Prefect flow. Use when the user says "wire the gate," "add checks to the nightly run," or after contracts exist and the gate runs green manually. Placement only; changes no checks and no pipeline logic.
---

Source: Matt Forrest, SpatialLab pipelines roadmap (https://forrest.nyc/go/spatial-lab/).

# Wire the Gate

The gate exists (05-run-the-gate); this skill puts it in the path.
Placement is the whole lesson: ingest → optimize → GATE → refresh.
Anything that fails the contract dies before the lake, so the catalog's
tables only ever contain data that kept its promises.

## Steps

1. Preconditions, checked in order: contracts exist for every table the
   nightly run refreshes (list any missing and stop — an unguarded
   table is a hole in the gate), and `./checks.sh` runs green by hand
   right now. Never wire in a red gate.
2. Show both edits as diffs. Wait for approval. Apply.
3. Verify with the full drill below. Report and stop.

## Edit 1 — run_nightly.sh (cron rung)

```bash
  # 2. optimize what changed
  ./optimize.sh

  # 2.5 THE GATE: contracts checked before anything touches the lake
  ./checks.sh

  # 3. refresh lake tables (only reached if the gate passed)
  ./refresh_lake.sh
```

One line, placed. `set -e` already does the stopping — a nonzero exit
from checks.sh ends the night with the FAILED marker, and refresh
never runs.

## Edit 2 — nightly_flow.py (Prefect rung)

```python
    run("ingest",       "./ingest.sh")
    run("optimize",     "./optimize.sh")
    run("contract gate", "./checks.sh")     # retries=0 on this one
    run("refresh lake", "./refresh_lake.sh")
```

The gate task gets ZERO retries — override the task default. A network
hiccup deserves a retry; a broken promise does not. Retrying a contract
violation is just failing slower. (In the template this means the gate
step uses its own task with retries=0, not the shared `run` task — show
that diff explicitly.)

## Verify: the full drill

1. Run the nightly by hand, all green, lake refreshed. Normal night.
2. Poison one silver file (the user picks; a 10-row truncation works).
3. Run the nightly again: ingest and optimize pass, the GATE fails with
   the named rule, refresh never executes.
4. The proof query: the lake table still has last night's full count —
   `SELECT count(*) FROM lake.{table}` — untouched, no rollback needed.
   The week 3 undo button is now the backup plan, not the plan.
5. Restore the real silver file, run green, report.

## This skill never

- Wires a gate that isn't currently green
- Changes check templates or contract values while placing the gate
- Puts the gate after the refresh (placement IS the feature)
- Adds retries to the gate task