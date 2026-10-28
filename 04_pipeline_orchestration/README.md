# 04 — Pipeline Orchestration

Run the whole pipeline (bronze → silver → lake) every night without
anyone touching it, and make failures visible. Two "rungs" of
orchestration run the same three step scripts: cron first, then Prefect.
Builds on the orchestration kit from Matt Forrest's SpatialLab; Matt's
original kit is kept locally for reference and is not in this repo.

## The three primitives

Every orchestrator has the same three parts:

| Primitive | What it does | Cron (rung one) | Prefect (rung two) |
|---|---|---|---|
| **Scheduler** | Decides when to run | the crontab line | the deployment's schedule |
| **Compute** | Runs the work | your shell, through `run_nightly.sh` | the `serve` process running `nightly_flow.py` |
| **State** | Remembers what happened | dated log files and a failure marker | the Prefect server's run history and UI |

An orchestrator orders **steps across systems** (download, optimize,
refresh). That's different from dbt's DAG (used later), which orders
**tables inside the warehouse**.

## What's in here

```
04_pipeline_orchestration/
├── README.md                              ← this overview, decisions, lessons
└── 04_pipeline_orchestration_runbook.md   ← the prompts, in order
```

Used by this step (elsewhere in the repo):

- `ingest.sh`, `optimize.sh`, `refresh_lake.sh` (repo root): the three
  step scripts. Each is a short list of calls to the numbered scripts, so
  all the logic lives in one place and works the same by hand or on a
  schedule.
- `run_nightly.sh` (repo root): rung one. Runs the three steps with
  `set -e`, a dated log in `logs/`, and a `logs/LAST_RUN_FAILED` marker
  on failure.
- `nightly_flow.py` (repo root): rung two. A Prefect flow with one task
  per step script, retries, and a 1 AM New York schedule.
- `scripts/04_pipeline_orchestration.sh`: the morning check and the cron
  helpers without the agent.
- `.claude/skills/04-schedule-with-cron/`, `04-stand-up-prefect/`,
  `04-schedule-with-prefect/`, `04-check-last-night/`: the agent skills.

## What runs each night

| Step | Layers or tables | Skipped when |
|---|---|---|
| `ingest.sh` | Every layer except NSI and land cover (large, change yearly; run by hand). Gauge daily values download only the last 90 days. | the new file is byte-identical to the old one |
| `optimize.sh` | Every silver layer except NSI | bronze isn't newer than silver |
| `refresh_lake.sh` | Every lake table except NSI, then snapshot expiry | the silver file's checksum hasn't changed |

On a night with no new data, every step skips its work: about 5 minutes
of downloads and no new lake snapshots. The gauge daily values are the
exception: they gain a day each night, so that table is rebuilt and
refreshed nightly.

## Decisions

**Prefect is the live scheduler; cron is the fallback.** Both are set for
1 AM, and running both would download the same files twice and compete
for the lake's single write lock. The cron line was removed when Prefect
took over. `run_nightly.sh` stays in the repo, and
`scripts/04_pipeline_orchestration.sh cron-install` puts it back if
needed.

**The schedule is 1 AM New York time, stated explicitly.** Cron uses the
Mac's local time. Prefect uses UTC unless a timezone is given, which
would have run the flow at 9 PM; the flow's schedule names
`America/New_York`.

**cron gets the `mgis` tools on its PATH.** cron doesn't activate the
environment, so `run_nightly.sh` sets `PATH` to the `mgis` bin folder.
This is an allowed exception to the `CLAUDE.md` rule against writing
environment prefixes into files, because this file exists to run
outside a terminal.

**Retries are on the Prefect tasks** (2 retries, 2 minutes apart). They
rescued a real run: FEMA dropped the connection and USGS returned a 504,
and the run still finished green. They don't help when a download fails
halfway, because the ingest script keeps partial temp files for
debugging and refuses to start until they're cleared; that run ends red,
which is intended.

**Tasks are named after their step** (`ingest`, `optimize`,
`refresh lake`), so the run page shows which step failed.

## Running it

Two terminals stay open, with the Mac plugged in and the lid open:

```bash
# Terminal 1: the server (UI and run history)
mamba activate mgis
prefect server start

# Terminal 2: the flow, waiting for 1 AM
mamba activate mgis
cd ~/Desktop/Career/Python/spatial_pipeline_agent
python3 nightly_flow.py
```

The dashboard is at http://localhost:4200. If either terminal is closed,
or the Mac is asleep at 1 AM, the run doesn't happen.

Each morning, check the result with `/04-check-last-night`, or without
the agent:

```bash
scripts/04_pipeline_orchestration.sh check
```

## Mac setup (once)

- **Full Disk Access for cron:** the repo is under `~/Desktop`, which
  macOS protects. System Settings → Privacy & Security → Full Disk
  Access → **+** → ⌘⇧G → `/usr/sbin/cron` → Open, with the toggle on.
- **Stay awake on power:** System Settings → Battery → Options →
  "Prevent automatic sleeping on power adapter when the display is off."
  Optionally, wake the Mac before the run:
  `sudo pmset repeat wakeorpoweron MTWRFSU 00:55:00`.
- **The "would like to administer your computer" pop-up** appears when an
  app changes the crontab. Click Allow.

## Results

| Run | Scheduler | Result |
|---|---|---|
| Manual test | cron (`run_nightly.sh`) | green, 6.5 min; first-time catch-up refreshes |
| Dead HCAD URL | cron | red: log ends `FAILED`, `LAST_RUN_FAILED` present, exit code 1, bronze untouched |
| Manual green | cron | green; every step skipped; marker cleared |
| `--once` test | Prefect | green, about 17 min; FEMA and USGS errors rescued by retries |
| Dead HCAD URL | Prefect | red after 3 attempts; the run page shows the failed `ingest` task |
| Restored | Prefect | green, 6 min |
| Oct 24, 1 AM | Prefect (scheduled) | green, 4 min 40 s; 8 of 9 layers unchanged |

The same failure, seen twice: under cron, you had to go and find the
marker file; under Prefect, a red run was waiting on the dashboard.

## Lessons

- **Nothing tells you a cron run failed.** The only signal is the marker
  file and the log, so someone has to look. That's the argument for
  rung two.
- **A manual run doesn't test cron's environment.** It uses your
  terminal's PATH and permissions. Test with a cron-like environment, or a
  one-minute cron line, before trusting 1 AM.
- **macOS blocks cron from `~/Desktop`** until cron has Full Disk Access;
  without it, the run fails silently with "Operation not permitted."
- **Prefect schedules default to UTC.** Always give a timezone.
- **`set -e` doesn't stop a block followed by `||`.** Chain the steps with
  `&&` inside it, as `run_nightly.sh` does.
- **Skill templates can replace `$0`.** When Claude Code loads a skill, it
  substituted `$0` in the skill's template with its first argument; the
  cron skill now uses `${0}`.
- **Skipping unchanged work keeps nightly runs cheap.** Without it, the
  lake would have grown by about 550 MB a night with no new data.
- **The server holds the state; `serve` is just compute.** Stopping
  `serve` turns the deployment Not Ready, but the run history stays.

## Not done here

Running the Prefect server and `serve` as background services (so no
terminals need to stay open), notifications when a run fails, and an
append-only refresh for the gauge daily table (snapshot expiry already
caps its growth; see step 03).
