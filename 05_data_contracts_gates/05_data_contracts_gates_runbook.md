# 05 — Data Contracts and the Gate: Runbook

The prompts, in order. See `README.md` in this folder for the four
geospatial clauses, the eight contracts, the decisions behind them, and
the results.

Rhythm: paste one prompt at a time, and don't move on until the current
one lands. Each prompt commits its own work as it goes.

## Setup (once)

- Skills at `.claude/skills/05-write-a-contract/`, `05-run-the-gate/` and
  `05-wire-the-gate/`.
- Steps 01–04 work: silver optimized, the lake cataloged, and the nightly
  Prefect flow serving (`prefect server start` in terminal 1,
  `python3 nightly_flow.py` in terminal 2).
- `data/` is in `.gitignore`, which also covers `data/quarantine/`.

---

## Prompt 0 — Prime

```
Read .claude/skills/05-write-a-contract/SKILL.md. Answer in five lines:
the four geospatial clauses generic tools forget, and why the extent
check also works as a CRS check. Then: where exactly does the gate sit
in our nightly run, and what does its placement protect? Do not run
anything.
```

**Should happen:** CRS, validity, nulls and extent; wrong-CRS
coordinates (feet, metres) land far outside the AOI box; the gate sits
between optimize and refresh, and it protects the lake.

## Prompt 1 — The first contract (census tracts)

```
/05-write-a-contract

Contract silver_census_tracts. Ask me your questions.
```

**Should happen:** it DESCRIBEs the table, then interviews you. My
answers:

| Question | Answer | Why |
|---|---|---|
| Row floor | 250 (exact) | frozen 2020 vintage; the count can't change |
| Freshness | 10 years | the source never changes; the clause exists only because the gate requires one |
| Extent slack | 0.05° | every tract sits inside the AOI (overhang 0.000°) |
| On violation | quarantine | stops the run the same way as halt, and saves the offending rows |
| Required columns | `geometry`, `bbox`, `GEOID` | the location and the join key |

Then approve, save and commit (the gate runs in Prompt 3, once
`checks.sh` is built):

```
Approved. Save it to contracts/silver_census_tracts.yaml. Don't run the
gate yet; I'll do that in a later step.

Then commit and push only contracts/silver_census_tracts.yaml. Show me
git status first. Commit message: "Contract for census tracts: row
floor, freshness, geometry and extent". If the push fails, stop and
show me the error; don't retry or force.
```

**Check yourself:** `required_columns` is short: the columns consumers
depend on, not all 14.

## Prompt 2 — Contract the rest

Matt's version lists four tables; this repo has seven more.

```
Write contracts for the remaining silver tables with the
05-write-a-contract skill, one at a time. First list every silver
table in the lake and confirm there are seven left after
silver_census_tracts. Matt's other three are overture_buildings,
fema_nfhl and tiger_counties; mine are usgs_gauge_locations,
usgs_gauge_daily, usgs_wbd_huc12 and usace_nsi_structures.

Reuse my tracts answers where they fit (quarantine on violation, a
short required_columns list). Ask me fresh for each row floor and each
freshness limit, and tell me how often each source really updates and
whether the nightly run rebuilds it.

usgs_gauge_daily has no geometry. Tell me how the skill handles a
non-spatial table before writing that contract.

Show me each contract for approval, and save it to contracts/ once I
approve it. Don't run the gate yet.

After all seven are saved, commit and push only the seven new files in
contracts/. Show me git status first. Commit message: "Contracts for
the remaining silver tables". If the push fails, stop and show me the
error; don't retry or force.
```

**Should happen:** seven short interviews. My answers are in the
contracts table in `README.md`. The ones that needed thought:

- **Overture max age:** 70 days, not 45. A freshness failure stops the
  whole run, so 45 days would freeze the lake every month until the
  pinned release is bumped.
- **FEMA:** also ask whether the download URL contains the release date.
  It doesn't: each county's portal URL redirects to the newest dated ZIP.
  Max age 400 days, with "# starting guess — revisit once the bronze log
  shows how often any AOI county's NFHL changes".
- **Tracts, counties, HUC12:** exact floors and 10-year limits, with a
  comment that the clause exists only because the gate requires one.
- **HUC12 extent slack:** 2.0°, just above the largest overhang the agent
  reports (1.881°). The counties need only 0.05°, because the AOI box was
  computed from them.
- **Gauge locations:** about 90% of 507 (456) and 400 days, as starting
  guesses.
- **Gauge daily:** "Contract without geometry; fix checks.sh after", a
  floor of today's count (the merge never deletes rows), and 26 hours.
- **NSI max age:** 730 days, with "# NSI releases are years apart;
  re-pull by hand when a new version is out".

**Check yourself:** if the agent restates an earlier answer, ask it to
show you the line in the contract file rather than trusting its memory.

## Prompt 3 — Build and run the gate

```
/05-run-the-gate

Create checks.sh and run it against all eight contracts in contracts/.

usgs_gauge_daily has no geometry. Make checks.sh skip the geometry
checks, the extent check and the quarantine copy for any contract
with no geometry: section, and still run the other checks for it.
Show me that change before saving, and update the 05-run-the-gate
skill to match.

Then show me one summary table: each contract and each check, PASS,
FAIL or SKIP, and the exit code. If a check fails on clean data,
don't change the data or the contract; show me the failure and what
the table really looks like, and wait for me.

Once every contract passes, commit and push checks.sh and the skill
change. Show me git status first. Commit message: "Data quality gate:
checks.sh for all eight contracts". If the push fails, stop and show
me the error; don't retry or force.
```

Before approving, ask for the whole change:

```
Approved. Save both edits and run the gate. Before committing, show
me the full git diff for checks.sh and the skill, with no lines left
out.
```

**Should happen:** eight contracts green (62 PASS and 3 SKIP in the
Rhode Island run), exit 0, and `SKIP` only for gauge daily's validity,
null geometry and extent. Open `checks.sh` and
read it; every check should be a query you recognize.

## Prompt 4 — Poison drills, by hand

Matt's drill breaks only the row count, which is a table-level failure
and never writes a quarantine file. The second drill breaks one row to
test the quarantine copy.

```
Poison drill. Don't fix anything until I say so.

1. Write a 10-row version of data/silver/silver_census_tracts.parquet
   over the real file. Run ./checks.sh and show me the failure exactly
   as the nightly run would see it: the summary table, the named rule,
   the exit code, and whether anything was written to data/quarantine/.

2. Then restore the real file with
   scripts/02_optimize_silver.sh --force for the tracts layer, and run
   ./checks.sh again to show it's green.

3. Second drill, to test the quarantine copy: write a version of the
   tracts file with all 250 rows, where one tract's geometry is moved
   far outside the AOI. Run ./checks.sh and show me the extent failure,
   the exit code, and the quarantine file (its path, row count, and the
   one GEOID in it).

4. Restore the real file again the same way, run ./checks.sh, and show
   me it's green. Then delete the drill's quarantine file and confirm
   data/quarantine/ is empty.

Don't touch the lake or any contract.
```

**Should happen:**

- **Drill 1:** `silver_census_tracts | volume | >=250 | 10 | FAIL`,
  exit 1, nothing in quarantine.
- **Drill 2:** extent FAIL, exit 1, and
  `data/quarantine/silver_census_tracts_<YYYYMMDD>.parquet` with exactly
  one row.
- **Both restores** are byte-identical to the original, and the gate
  ends green.

Nothing to commit: everything here is under `data/`. Finish in one
sitting rather than leaving a poisoned file overnight.

## Prompt 5 — Wire it in

```
/05-wire-the-gate

Put ./checks.sh between optimize and refresh in both run_nightly.sh
and nightly_flow.py. In the flow, the gate task gets retries=0 (the
run task keeps its 2 retries), and its task name in the Prefect UI
should be "contract gate". Show me both diffs before saving, and
change nothing else.

After saving, tell me exactly what I need to restart for the change
to take effect at 2 AM tonight.

Then commit and push run_nightly.sh and nightly_flow.py. Show me git
status first. Commit message: "Nightly runs: contract gate between
optimize and refresh". If the push fails, stop and show me the error;
don't retry or force.
```

When it shows the diffs:

```
Approved. Also update the header comment in run_nightly.sh so it says
the gate runs between optimize and refresh, without mentioning a
course week. Then save, commit and push with that message.
```

**Should happen:**

- `run_nightly.sh`: one new line, `./checks.sh &&`, between
  `./optimize.sh &&` and `./refresh_lake.sh &&`.
- `nightly_flow.py`: one new line,
  `run.with_options(retries=0)("contract gate", "./checks.sh")`.

**Then restart the serve process** in terminal 2 (Ctrl+C, then
`python3 nightly_flow.py`), not while a run is in progress. The server
in terminal 1 stays as it is.

## Prompt 6 — The full drill, through the real pipeline

Restart the serve process first (Prompt 5), so it has the gate.

```
Run the verify drill from the 05-wire-the-gate skill through the real
pipeline. Trigger each run with prefect deployment run 'nightly-ri/nightly-ri'
so it goes through the serve process like the 2 AM run.

1. Clean run: trigger it and show me it ends green, with a
   "contract gate" task between optimize and refresh lake.

2. Note the current row count of lake.silver_census_tracts and its
   newest snapshot id.

3. Poison: write a 10-row version of
   data/silver/silver_census_tracts.parquet over the real file, then
   trigger the run again. Show me: the run's final state, which task
   failed, the gate's table in the run log, and that refresh lake
   never ran. Then prove the lake is untouched: the same row count
   (250) and no new snapshot for silver_census_tracts.

4. Restore the real file with scripts/02_optimize_silver.sh --force
   for the tracts layer, confirm it matches the original checksum,
   then trigger the run once more and show me it ends green.

Don't change any script, contract or config. Nothing to commit.
```

**Should happen:** green, red, green on the Prefect runs page. The red
run fails at `contract gate` on a single attempt, `refresh lake` never
starts, and the lake keeps 250 tracts with no new snapshot. Optimize
doesn't overwrite the poisoned file, because silver is newer than
bronze; that's what makes the drill realistic.

Allow about an hour for the three runs, and finish well before 2 AM.

## Prompt 7 — The morning habit, upgraded

The morning after the gate is wired in:

```
/04-check-last-night
```

**Should happen:** the verdict first, then the evidence, now including
the `contract gate` step. A gate failure shows as FAILED at
`contract gate`, with the rule named in the run log.

## Prompt 8 — Cold-test rehearsal (you, no agent)

Close the agent. Blank terminal: pick any table, write a contract with a
volume floor and an extent check, run one DuckDB query that catches a
poisoned row, and show the red.

### My solution (from the Harris County run, the course example)

Everything happens in one DuckDB session. Prefect, the lake and the
silver files are not touched: the table is copied into DuckDB's memory,
and the poisoned row only ever exists there. Use a third terminal, so
the two Prefect terminals keep running. From the repo root:

```bash
mamba activate mgis
cd ~/Desktop/Career/Python/natural_hazard_pipeline
mkdir -p cold_test/contracts_practice
duckdb
```

**1. Look at the table** to get the schema and the count:

```sql
LOAD spatial;
DESCRIBE SELECT * FROM read_parquet('data/silver/silver_census_tracts.parquet');
SELECT count(*) FROM read_parquet('data/silver/silver_census_tracts.parquet');
```

```
│ STATEFP  varchar                                                    │
│ COUNTYFP varchar                                                    │
│ TRACTCE  varchar                                                    │
│ GEOID    varchar                                                    │
│ NAME     varchar                                                    │
│ NAMELSAD varchar                                                    │
│ MTFCC    varchar                                                    │
│ FUNCSTAT varchar                                                    │
│ ALAND    bigint                                                     │
│ AWATER   bigint                                                     │
│ INTPTLAT varchar                                                    │
│ INTPTLON varchar                                                    │
│ geometry geometry('ogc:crs84')                                      │
│ bbox     struct(xmin double, ymin double, xmax double, ymax double) │

│ count_star() │
│         1115 │
```

The geometry type carries its CRS (`ogc:crs84`, the same as EPSG:4326
with longitude first), and `GEOID` is the ID column.

**2. Write the contract by hand** in VS Code, at
`cold_test/contracts_practice/silver_census_tracts.yaml`, using the
schema and my own values:

- `table:` the table name
- `required_columns:` `geometry`, `bbox` and `GEOID`
- `extent:` `bbox: aoi` and `tolerance_deg: 0.05`
- `volume:` `min_rows: 1115`
- `on_violation: quarantine`

DuckDB doesn't read the YAML. The query in step 3 is the test of what
it promises.

**3. Copy the table into memory and run the check.** The AOI box comes
from `configs/_aoi.yaml`, plus 0.05° of slack:

```sql
CREATE TABLE tracts AS
  SELECT * FROM read_parquet('data/silver/silver_census_tracts.parquet');

WITH checks AS (
  SELECT
    count(*) AS row_count,
    count(*) FILTER (
      WHERE ST_XMin(geometry) < -95.96 - 0.05
         OR ST_XMax(geometry) > -94.91 + 0.05
         OR ST_YMin(geometry) < 29.49 - 0.05
         OR ST_YMax(geometry) > 30.17 + 0.05
    ) AS outside_aoi
  FROM tracts
)
SELECT row_count, outside_aoi,
       CASE WHEN row_count >= 1115 AND outside_aoi = 0
            THEN 'GREEN' ELSE 'RED' END AS verdict
FROM checks;
```

```
│ row_count │ outside_aoi │ verdict │
│      1115 │           0 │ GREEN   │
```

**4. Poison one row** (in memory only) by moving one tract into the
Atlantic:

```sql
UPDATE tracts
SET geometry = ST_Point(-45.0, 29.8)
WHERE GEOID = '48201100001';
```

**5. Run the step 3 check again and show the red.** Run only the
`WITH checks AS` query, not the `CREATE TABLE` above it: the table
already exists, so `CREATE TABLE` stops with
`Catalog Error: Table with name "tracts" already exists!`.

```
│ row_count │ outside_aoi │ verdict │
│      1115 │           1 │ RED     │
```

**6. List the poisoned row:**

```sql
SELECT GEOID, ST_XMin(geometry) AS lon
FROM tracts
WHERE ST_XMin(geometry) > -94.91 + 0.05;
```

```
│    GEOID    │  lon   │
│ 48201100001 │  -45.0 │
```

**7. Restore from the untouched silver file and show the green.**
`CREATE OR REPLACE` replaces the poisoned copy:

```sql
CREATE OR REPLACE TABLE tracts AS
  SELECT * FROM read_parquet('data/silver/silver_census_tracts.parquet');
```

Then run the step 3 check once more:

```
│ row_count │ outside_aoi │ verdict │
│      1115 │           0 │ GREEN   │
```

Green, red, green: the promise is written down, one query tests it, and
the query catches the broken row. Type `.quit` to finish. `cold_test/`
is in `.gitignore`, so nothing here goes into git.

**Optional, a volume poison:** after step 3, run
`DELETE FROM tracts WHERE GEOID <> '48201100001';` to keep a single
row, then the check. It goes RED on `row_count`. Restore with step 7.

## Prompt 9 — Commit

Most of the week's work was committed prompt by prompt. The loose end
was Python's cache folder:

```
Add __pycache__/ to .gitignore. Show me git status, then commit and
push .gitignore with the message "Ignore Python cache folders". If
the push fails, stop and show me the error; don't retry or force.
```

---

## Without the agent

From the repo root, with `mgis` active:

```bash
./checks.sh                                         # run the gate against every contract
echo $?                                             # 0 = green, 1 = a promise was broken
ls data/quarantine/                                 # offending rows from a row-level failure
scripts/02_optimize_silver.sh --force census_tracts # rebuild one silver layer after a fix
```

To change a promise on purpose (a new release, a deliberate trim), edit
that table's YAML in `contracts/`, run `./checks.sh`, and commit the
contract. Never change `checks.sh` to make a table pass.
