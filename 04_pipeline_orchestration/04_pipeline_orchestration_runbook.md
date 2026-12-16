# 04 — Pipeline Orchestration: Runbook

The prompts, in order. See `README.md` in this folder for the three
primitives, the decisions behind these prompts, and the results.

Rhythm: paste one prompt at a time, and don't move on until the current
one lands.

## Setup (once)

- Skills at `.claude/skills/04-schedule-with-cron/`, `04-stand-up-prefect/`,
  `04-schedule-with-prefect/` and `04-check-last-night/`.
- Steps 01–03 work by hand: `scripts/01_ingest_bronze.sh`,
  `scripts/02_optimize_silver.sh` and `scripts/03_build_datalake.sh`.
- The Mac setup from the README: Full Disk Access for cron, and "Prevent
  automatic sleeping on power adapter".

---

## Prompt 0 — Prime

```
Read .claude/skills/04-schedule-with-cron/SKILL.md. Then answer in four
lines: the three primitives of any orchestrator, and what cron uses for
each of the three. Then tell me the difference between an orchestrator's
DAG and dbt's DAG in two sentences. Do not run anything.
```

**Should happen:** scheduler / compute / state, mapped to cron as the
crontab line / your shell / a log file. dbt orders tables inside the
warehouse; an orchestrator orders steps across systems.

## Prompt 1 — The step scripts

```
Plan first. Don't write anything until I approve.

Create three step scripts in the repo root, each with #!/bin/sh and
set -e, made executable:

- ingest.sh: calls scripts/01_ingest_bronze.sh for each layer to run
  nightly. Include every layer except usace_nsi_structures,
  mrlc_land_cover and usgs_wbd_huc12 (large downloads that change yearly,
  or a source that no longer changes); list those as "run by hand".
- optimize.sh: one call to scripts/02_optimize_silver.sh per silver
  layer, with --force --if-changed.
- refresh_lake.sh: one call to scripts/03_build_datalake.sh refresh per
  lake table.

Each numbered script should skip work when nothing changed, write
safely, and refuse a refresh that loses more than half a table's rows.
Show me any changes to the numbered scripts before saving.
```

**Should happen:** three short scripts that only call the numbered
scripts. All logic (skipping unchanged work, safe writes, the bbox rule,
the guard before a lake swap) lives in the numbered scripts.

## Prompt 2 — Rung one: cron

```
/04-schedule-with-cron

Nightly at 2 AM local. All three steps in order (ingest.sh,
optimize.sh, refresh_lake.sh).

Mac-specific things to handle:
1. cron doesn't activate the mgis environment. In run_nightly.sh, put
   the mgis tools on PATH (find the mgis bin folder and show me the
   path). This is an allowed exception to the CLAUDE.md rule about not
   writing environment prefixes into files.
2. My repo is under ~/Desktop, which macOS protects. Tell me exactly
   how to give cron Full Disk Access, and how to confirm it worked,
   before installing the crontab line.
3. Run the pipeline under caffeinate -i so the Mac doesn't sleep
   partway through.

Show me crontab -l before installing anything.
```

**Should happen:** `run_nightly.sh` with `set -e`, a dated log and the
`LAST_RUN_FAILED` marker; `crontab -l` shown before the install; a
one-minute cron test of Full Disk Access; then a manual test run with the
log tail. Check the schedule comment spells out the hour.

**If macOS asks whether VS Code may "administer your computer":** click
Allow; it's the crontab change.

## Prompt 3 — Break rung one

```
Point the TIGER counties URL in configs/06_tiger_counties.yaml at a dead
address, run ./run_nightly.sh by hand, and show me exactly what a cron failure
looks like: the log tail, the marker file, the exit code. Then put
the config back.
```

**Should happen:** the log ends `=== FAILED ...`, `logs/LAST_RUN_FAILED`
exists, exit code 1, and the bronze file is untouched. Nothing told you;
you had to look.

Then clear the marker with a green run rather than deleting it:

```
Don't delete the marker by hand. Run ./run_nightly.sh once more with
the restored config, and show me the exit code, the log tail, and
that logs/LAST_RUN_FAILED is gone.
```

## Prompt 4 — Stand up Prefect

```
/04-stand-up-prefect
```

**Should happen:** Prefect installed into `mgis` with pip, the profile's
`PREFECT_API_URL` set, then the skill hands you the server command:

```bash
mamba activate mgis
prefect server start
```

Run it in its own terminal and leave it open. http://localhost:4200
shows an empty dashboard, which is the correct end state.

## Prompt 5 — Rung two: Prefect

```
/04-schedule-with-prefect

Wrap the same three scripts (ingest.sh, optimize.sh, refresh_lake.sh).
Nightly at 2 AM, retries per the skill.

The cron line from rung one also runs the pipeline at 2 AM, and both
would compete for the same files and the lake's write lock. Once the
--once test run is green and the flow is serving, remove the 2 AM line
from my crontab (show me crontab -l before and after). Keep
run_nightly.sh in the repo as the rung-one version.
```

**Should happen:** `nightly_flow.py` with one task per script,
`check=True`, no try/except, and a schedule with
`timezone="America/New_York"` (without it, Prefect uses UTC). A green
`--once` run, then you start serving in a second terminal:

```bash
mamba activate mgis
cd ~/Desktop/Career/Python/natural_hazard_pipeline
python3 nightly_flow.py
```

To name the tasks after their steps in the UI:

```
In nightly_flow.py, add task_run_name="{step_name}" to the @task
decorator. Change nothing else. Show me the diff before saving.
```

**The kill test:** Ctrl+C the serve process; Deployments shows Not Ready,
but the run history stays. Then restart `python3 nightly_flow.py`.

## Prompt 6 — Break rung two

```
Point the TIGER counties URL in configs/06_tiger_counties.yaml at a dead
address, then trigger the deployment once from the command line
(prefect deployment run 'nightly-ri/nightly-ri'), so it runs through the
serve process like the 2 AM run will.

Walk me through what Prefect shows: the retries, the red state, which
task failed, and the error. Then restore the config (confirm git diff
on it is empty) and trigger it again so it ends green.
```

**Should happen:** as first built, the `ingest` task retried twice (with
2-minute pauses), then turned red. Since Dec 16 `ingest.sh` retries only
the failed layer itself (2 times, 25 minutes apart, see the README), the
other layers still land, and every task finishes green; the run itself
ends red with `DEGRADED: INGEST PARTIAL: failed layers: tiger_counties`.
The run page shows the failed layer in the `ingest` log. Then a green run
next to it.

## Prompt 7 — The morning habit

```
/04-check-last-night
```

**Should happen:** a one-line verdict first (GREEN, DEGRADED, FAILED, or
SILENT if the Mac slept), then the evidence. DEGRADED means every task
ran but ingest could not land some layers: it names them and the date of
each one's last good ingest. It's read-only; if it offers to fix
something, that's a boundary violation.

## Prompt 8 — Cold-test rehearsal (you, no agent)

Close the agent. Blank terminal: wrap three commands in a run script
with `set -e` and a dated log, install a crontab line without clobbering
the existing crontab, break one step, and show the failure is visible.

### My solution (from the Harris County run, the course example)

Harmless practice commands (listing and counting files) in
`cold_test/cron_practice/`, so the real pipeline isn't touched. Keep the
two Prefect terminals running; do this in a third.

**1. The run script,** `cold_test/cron_practice/run_practice.sh`:

```sh
#!/bin/sh
# Practice run script: three steps, set -e, dated log, failure marker.
set -e                       # first failure stops everything
cd "$(dirname "${0}")"       # braces on purpose: skill arguments replace the unbraced form when this file loads
mkdir -p logs
LOG="logs/run_$(date +%Y%m%d_%H%M).log"

{
  echo "=== started $(date) ===" &&
  echo "step 1: list configs" && ls ../../configs &&
  echo "step 2: count bronze files" && ls ../../data/bronze | wc -l &&
  echo "step 3: done" &&
  echo "=== finished OK $(date) ==="
} >> "$LOG" 2>&1 || {
  echo "=== FAILED $(date) ===" >> "$LOG"
  touch logs/LAST_RUN_FAILED
  exit 1
}
rm -f logs/LAST_RUN_FAILED
```

The steps are chained with `&&` because `set -e` doesn't stop a block
that's followed by `||`.

**2. Make it executable and test it by hand,** from the repo root:

```bash
chmod +x cold_test/cron_practice/run_practice.sh
cold_test/cron_practice/run_practice.sh
echo $?
cat cold_test/cron_practice/logs/run_*.log
```

Expect exit code `0`, and a log that lists the configs, counts the bronze
files and ends `=== finished OK ... ===`.

**3. Install a crontab line without clobbering the existing crontab**
(every 2 minutes, for the test), from the repo root:

```bash
(crontab -l 2>/dev/null; echo "*/2 * * * * $PWD/cold_test/cron_practice/run_practice.sh") | crontab -
crontab -l
```

`crontab -l` (or nothing) keeps the existing lines, `echo` adds the new
one, and `| crontab -` installs the combination. A new log appears every
2 minutes.

**4. Break one step:** in the script, change `ls ../../configs` to
`ls ../../no_such_folder` and save.

**5. Show the failure is visible,** after the next cron run:

```bash
ls cold_test/cron_practice/logs
tail -3 cold_test/cron_practice/logs/run_*.log
```

What it showed:

```
$ ls -l cold_test/cron_practice/logs
-rw-r--r--@ 1 pamelagreen  staff    0 Oct 24 10:50 LAST_RUN_FAILED
-rw-r--r--@ 1 pamelagreen  staff  536 Oct 24 10:41 run_20261024_1041.log
-rw-r--r--@ 1 pamelagreen  staff  536 Oct 24 10:44 run_20261024_1044.log
-rw-r--r--@ 1 pamelagreen  staff  536 Oct 24 10:46 run_20261024_1046.log
-rw-r--r--@ 1 pamelagreen  staff  162 Oct 24 10:48 run_20261024_1048.log
-rw-r--r--@ 1 pamelagreen  staff  162 Oct 24 10:50 run_20261024_1050.log

$ more cold_test/cron_practice/logs/run_20261024_1048.log
=== started Sat Oct 24 10:48:00 EDT 2026 ===
step 1: list configs
ls: ../../no_such_folder: No such file or directory

$ tail -1 cold_test/cron_practice/logs/run_20261024_1048.log
=== FAILED Sat Oct 24 10:48:00 EDT 2026 ===
```

The failure is visible three ways:

- **The marker:** `LAST_RUN_FAILED` exists, with the time of the last run.
  It's empty on purpose; its presence is the signal.
- **The log sizes:** they drop from 536 to 162 bytes once the step breaks,
  because the run stops at step 1 (`set -e`).
- **The last line:** the log ends with `=== FAILED ... ===`.

**6. Clean up:** remove only the practice line:

```bash
crontab -l | grep -v run_practice.sh | crontab -
crontab -l
```

## Prompt 9 — Commit

```
Commit and push the week's work:
- Stage the step scripts, run_nightly.sh, nightly_flow.py,
  requirements.txt and .gitignore if they've changed. Nothing in data/,
  logs/ or cold_test/ (check logs/ is in .gitignore).
- Commit message: "Nightly runs: cron and Prefect, same pipeline,
  loud failures"
- Show me git status first. If the push fails, stop and show me the
  error; don't retry or force.
```

**Should happen:** often little or nothing to commit, since each prompt
committed as it went.

---

## Without the agent

`scripts/04_pipeline_orchestration.sh` covers the morning check and the
cron line:

```bash
scripts/04_pipeline_orchestration.sh check          # GREEN / DEGRADED / FAILED / SILENT, then the evidence
scripts/04_pipeline_orchestration.sh run            # run ./run_nightly.sh once now
scripts/04_pipeline_orchestration.sh cron-status    # show the crontab
scripts/04_pipeline_orchestration.sh cron-install   # add the 2 AM line, keeping other lines
scripts/04_pipeline_orchestration.sh cron-remove    # remove only that line
```

Don't install the cron line while the Prefect flow is serving; both
would run at 2 AM.
