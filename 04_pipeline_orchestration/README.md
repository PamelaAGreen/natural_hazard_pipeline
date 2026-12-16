# 04 — Pipeline Orchestration

Run the whole pipeline (bronze → silver → lake) every night without
anyone touching it, and make failures visible. Two "rungs" of
orchestration run the same three step scripts: cron first, then Prefect.
Builds on the orchestration kit from
[Matt Forrest's SpatialLab (Modern GIS)](https://forrest.nyc/go/spatial-lab/).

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
  per step script, retries, and a 2 AM New York schedule.
- `scripts/04_pipeline_orchestration.sh`: the morning check and the cron
  helpers without the agent.
- `.claude/skills/04-schedule-with-cron/`, `04-stand-up-prefect/`,
  `04-schedule-with-prefect/`, `04-check-last-night/`: the agent skills.

## What runs each night

| Step | Layers or tables | Skipped when |
|---|---|---|
| `ingest.sh` | Every layer except NSI, HUC12 and land cover (large downloads that change yearly, or a source that no longer changes; run by hand). Gauge daily values download only the last 90 days. A failed layer keeps its last bronze file and is retried later; the run ends DEGRADED if it never lands. | the new file is byte-identical to the old one |
| `optimize.sh` | Every silver layer except NSI | bronze isn't newer than silver |
| `checks.sh` (the contract gate, step 05) | Every contract, between optimize and refresh | never skipped; a broken promise stops the run before the lake is touched |
| `refresh_lake.sh` | Every silver-backed lake table except NSI, then snapshot expiry | the silver file's checksum hasn't changed |

On a night with no new data, every step skips its work: in the test run a
clean ingest pass took 2 min 45 s and the other steps about 11 s
together. Once a table's checksum is recorded, an unchanged table adds no
snapshot (the test run refreshed five tables once to start their
records). The gauge daily values are the
exception: they gain a day each night, so that table is rebuilt and
refreshed nightly.

## Decisions

**Prefect is the live scheduler; cron is the fallback.** Both would run at
2 AM, and running both would download the same files twice and compete
for the lake's single write lock. No cron line is installed here
(`crontab -l` is empty). `run_nightly.sh` stays in the repo, and
`scripts/04_pipeline_orchestration.sh cron-install` puts it back if
needed.

**The schedule is 2 AM New York time, stated explicitly.** Cron uses the
Mac's local time. Prefect uses UTC unless a timezone is given, which
would have run the flow at 10 PM; the flow's schedule names
`America/New_York`.

**cron gets the `mgis` tools on its PATH.** cron doesn't activate the
environment, so `run_nightly.sh` sets `PATH` to the `mgis` bin folder.
This is an allowed exception to the `CLAUDE.md` rule against writing
environment prefixes into files, because this file exists to run
outside a terminal.

**Retries on the Prefect tasks** (2 retries, 2 minutes apart) cover
`optimize`, `refresh lake` and `transform`. They rescued an early test
run: the HUC12 service returned a 504, Prefect waited 2 minutes and re-ran
the whole ingest, and the run finished green. The `contract gate` has no
retries: a broken promise is not a network hiccup. `ingest` has no task
retries any more (see the next decision).

**A failed layer doesn't stop the night.** `ingest.sh` used to stop at
the first failed layer, so one government server having a bad night (FEMA
returned 500, 502 and 503 on Dec 13 and Dec 16) meant the layers after it
were never fetched, and the whole ingest was re-run three times. Now
`ingest.sh` lands every layer, keeps the last good bronze file of any layer
that fails (`01_ingest_bronze.sh` never replaces bronze on failure), then
retries only the failed layers, 2 times, 25 minutes apart. Each download
is tried twice (`curl --retry 1`) and each try is capped at 300 seconds
(`CURL_MAX_TIME`, set by `ingest.sh` for the nightly run only; hand runs
have no cap). 300 seconds is 20 times the slowest FEMA county download in
the run history (15 s) and half of the 10-minute hang on Dec 16. A bad
night sends 6 requests to a failing FEMA URL, not 12. If a layer still
fails, `ingest.sh` ends with `INGEST PARTIAL: failed layers: <names>` and
exit status 3. A failed layer leaves its temp files in
`data/_tmp/failed/`; nothing cleans that folder, so look in it now and then.
Because a retry re-downloads all five FEMA counties, a late-county
failure leaves several ZIPs there.

**A partial ingest ends DEGRADED, not green.** The flow accepts exit
status 3 from `ingest` only, runs `optimize`, `contract gate`,
`refresh lake` and `transform` as usual, and then raises
`DEGRADED: INGEST PARTIAL: failed layers: ...`. The run page shows five
green tasks and a red run, and the morning check reports **DEGRADED**,
naming each failed layer and the date of its last good ingest. The
contract gate will not catch this soon: freshness limits are in the
hundreds of days (FEMA: 400), so a stale layer passes the gate. DEGRADED
is the signal. Any other nonzero exit from `ingest.sh` is a real failure
and stops the run at `ingest` as before. The cost is time: a bad night
holds the later steps back by up to about 50 minutes of waiting plus the
attempts.

**Tasks are named after their step** (`ingest`, `optimize`,
`contract gate`, `refresh lake`), so the run page shows which step failed.

## Running it

Two terminals stay open, with the Mac plugged in and the lid open:

```bash
# Terminal 1: the server (UI and run history)
mamba activate mgis
prefect server start

# Terminal 2: the flow, waiting for 2 AM
mamba activate mgis
cd ~/Desktop/Career/Python/natural_hazard_pipeline
python3 nightly_flow.py
```

The dashboard is at http://localhost:4200. If either terminal is closed,
or the Mac is asleep at 2 AM, the run doesn't happen. If the server also
shows flows from other projects, list this one's runs with
`prefect flow-run ls --flow-name nightly-ri`.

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
  `sudo pmset repeat wakeorpoweron MTWRFSU 01:55:00`.
- **The "would like to administer your computer" pop-up** appears when an
  app changes the crontab. Click Allow.

## Results

**Rhode Island build, 2026-10-29**

| Run | Scheduler | Result |
|---|---|---|
| `--once` test | Prefect | green, 9 min 9 s: `ingest` 8 min 56 s including one retry (a 504 from the HUC12 service ended the first attempt after 4 min 11 s; the second took 2 min 45 s); `optimize` under 1 s; `contract gate` 5 s; `refresh lake` 5.5 s, five tables refreshed (snapshots 11–15) |
| 2 AM, first scheduled run | Prefect | the night of Oct 29 → 30; not recorded yet |

**From the Harris County run (the course example):**

| Run | Scheduler | Result |
|---|---|---|
| Manual test | cron (`run_nightly.sh`) | green, 6.5 min; first-time catch-up refreshes |
| Dead download URL | cron | red: log ends `FAILED`, `LAST_RUN_FAILED` present, exit code 1, bronze untouched |
| Manual green | cron | green; every step skipped; marker cleared |
| `--once` test | Prefect | green, about 17 min; FEMA and USGS errors rescued by retries |
| Dead download URL | Prefect | red after 3 attempts; the run page shows the failed `ingest` task |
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
  one-minute cron line, before trusting 2 AM.
- **macOS blocks cron from `~/Desktop`** until cron has Full Disk Access;
  without it, the run fails silently with "Operation not permitted."
- **Prefect schedules default to UTC.** Always give a timezone.
- **`set -e` doesn't stop a block followed by `||`.** Chain the steps with
  `&&` inside it, as `run_nightly.sh` does.
- **Skill templates can replace `$0`.** When Claude Code loads a skill, it
  substituted `$0` in the skill's template with its first argument; the
  cron skill now uses `${0}`.
- **Skipping unchanged work keeps nightly runs cheap.** Without it, the
  lake would have grown by up to the size of the whole lake (249.4 MB of
  current tables here) a night with no new data.
- **The server holds the state; `serve` is just compute.** Stopping
  `serve` turns the deployment Not Ready, but the run history stays.

## Not done here

Running the Prefect server and `serve` as background services (so no
terminals need to stay open), notifications when a run fails, and an
append-only refresh for the gauge daily table (snapshot expiry already
caps its growth; see step 03).
