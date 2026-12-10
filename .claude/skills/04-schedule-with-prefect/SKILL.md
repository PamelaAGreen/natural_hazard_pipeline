---
name: 04-schedule-with-prefect
description: Wrap the same pipeline in a Prefect flow - tasks with retries, a cron schedule, run history in a UI, and visible failures. Rung two of orchestration. Use when the user says "set up prefect," "give the pipeline retries," "I want to see my runs," or has outgrown the cron marker-file. Wraps existing commands; never rewrites them.
---

Source: Matt Forrest, SpatialLab pipelines roadmap (https://forrest.nyc/go/spatial-lab/).
Adapted by Pamela Green to run for any area of interest (Rhode Island is the worked example).

# Schedule with Prefect

Same three primitives as cron — scheduler, compute, state — but now
state has a face: a UI with run history, durations, and red/green
states, plus retries when a government server hiccups at 2 AM. The
flow wraps the SAME commands cron ran. If the pipeline logic changes
while adding Prefect, something went wrong.

## Steps

1. Confirm Prefect is standing: `prefect version` works and the server
   answers at http://127.0.0.1:4200. If either fails, stop and point
   the user at 04-stand-up-prefect first — setup and scheduling are
   different tasks.
2. Show the flow file built from the template — each step is the
   existing command as a task, nothing more. Wait for approval, save
   as `nightly_flow.py`.
3. Test run: `python3 nightly_flow.py --once` equivalent (call the flow
   directly). Show the run going green in the terminal output.
4. Start the two long-lived pieces (user runs these, two terminals):
   - `prefect server start` → UI at http://localhost:4200
   - `python3 nightly_flow.py` → serves the deployment on its cron schedule
5. Verify in the UI: the deployment exists, the manual run is green.
   Report and stop.

## The flow template (fixed — fill commands and schedule only)

```python
from prefect import flow, task
from prefect.schedules import Cron
import subprocess, sys

@task(retries=2, retry_delay_seconds=120, task_run_name="{step_name}")
def run(step_name: str, cmd: str):
    print(f"--- {step_name} ---")
    subprocess.run(cmd, shell=True, check=True)   # check=True: loud failures

@flow(name="nightly-ri", log_prints=True)
def nightly_ri():
    run("ingest",       "./ingest.sh")
    run("optimize",     "./optimize.sh")
    # 05-wire-the-gate adds ./checks.sh here, with retries=0
    run("refresh lake", "./refresh_lake.sh")

if __name__ == "__main__":
    if "--once" in sys.argv:
        nightly_ri()                               # manual test run
    else:
        nightly_ri.serve(name="nightly-ri",
                         schedule=Cron("0 2 * * *", timezone="America/New_York"))
```

Rules for the fill-in:
- The commands are the same scripts cron ran (or the same per-config
  commands from weeks 1-3). Wrapping is the whole job.
- Retries live on tasks, not inside commands. Two retries, two minutes
  apart, is the starting point — a flaky county server usually recovers;
  a real failure won't, and should end red.
- No try/except inside tasks. Prefect's red state IS the error handling.
- The cron string: same schedule-math honesty as rung one; say what
  2 AM means on this machine, and always give the timezone (without it
  Prefect uses UTC, so "0 2" would run at 10 PM New York time).

## What Prefect adds over cron (say it in the report)

- Retries: a 504 from a government server at 2 AM no longer kills the night
- State with a face: every run, every duration, red or green, at
  localhost:4200 — instead of ls-ing a logs directory
- The trade: two processes must stay alive (server + serve). On a
  laptop that sleeps, runs don't happen — fine for learning, and the
  reason real deployments live on an always-on machine.

## Verify block

- Terminal: the --once run completed with all three tasks green
- UI: deployment "nightly-ri" listed with the cron schedule; the run
  visible in history
- The kill test: stop the serve process, note that the UI shows it —
  state outliving the process is the point

## This skill never

- Rewrites pipeline commands while wrapping them
- Adds Prefect Cloud, work pools, or Docker — serve + local server is
  rung two; the rest is a graduation for another day
- Buries a failure: check=True and no-try/except are non-negotiable
