# 03 — Build the Data Lake: Runbook

The prompts, in order. See `README.md` in this folder for what the lake
is, the decisions behind these prompts, and the results.

Rhythm: paste one prompt at a time, and don't move on until the current
one lands.

## Setup (once)

- Skills at `.claude/skills/03-set-up-ducklake/SKILL.md`,
  `03-refresh-a-table/SKILL.md` and `03-time-travel/SKILL.md`.
- `configs/_aoi.yaml` has `silver_crs` and `measure_crs` at the left
  margin (not indented, not in quotes).
- `CLAUDE.md` has the measurements rule: transform to `measure_crs` from
  `configs/_aoi.yaml` for any area or distance calculation.
- The DuckDB UI extension is installed: `duckdb -c "INSTALL ui;"`
- `scripts/lake_ui.sh` and `scripts/lake.sh` are runnable:
  `chmod +x scripts/lake_ui.sh scripts/lake.sh`

**Only one program can write to the lake at a time.** Close the DuckDB UI
before any prompt that changes the lake (1, 3, 4, 5).

---

## Prompt 0 — Prime

```
Read .claude/skills/03-set-up-ducklake/SKILL.md. Then explain back to me
in three sentences: the difference between a table format and a catalog,
which of the two jobs DuckLake does, and why we are NOT registering the
COG and Zarr files. Do not run anything.
```

**Should happen:** DuckLake does both jobs; rasters are managed by their
own formats, not table catalogs.

## Prompt 1 — Setup

```
/03-set-up-ducklake

Register all eight silver files (seven vector layers and the gauge daily
table). Add data/catalog/ and data/lake/ to .gitignore if they're not
there.
```

**Should happen:** the plan, then one command with eight `CREATE TABLE`
lines, then the verify table: file rows vs lake rows matching for all
eight (250 / 8,346 / 630,131 / 5 / 500,844 / 182,462 / 507 / 76), plus
the first snapshots.

**Check yourself:** table names match file names exactly.

## Prompt 2 — Life with names

```
Using the lake catalog, show me: total buildings, total structures, and
the five biggest flood zones by area from silver_fema_nfhl. Table names
only — if any query touches a file path in data/, stop and redo it.
```

**Should happen:** every query uses `lake.silver_*` names. Areas come out
in km², because the `CLAUDE.md` rule makes Claude transform to
`measure_crs`.

**Expect:** 630,131 buildings and 500,844 structures; the five biggest
zones are X (2,451.97 km²), AE (168.60), VE (142.93), A (142.24) and
OPEN WATER (31.07).

## Prompt 2.5 — Connect like a database (the UI)

Run yourself, from the repo root:

```bash
scripts/lake_ui.sh
```

It attaches the lake, opens the DuckDB UI in your browser, and makes the
CRS settings from `configs/_aoi.yaml` available as `silver_crs()` and
`measure_crs()`. Click **+** next to **Notebooks**, paste this into the
cell, and run it with **Cmd + Enter**:

```sql
SELECT fld_zone,
       count(*) AS zones,
       round(sum(ST_Area(ST_Transform(geometry, silver_crs(), measure_crs(), always_xy := true))) / 1e6, 2) AS total_area_km2
FROM lake.silver_fema_nfhl
GROUP BY fld_zone
ORDER BY zones DESC;
```

**Should happen:** all eight `lake.silver_*` tables in the sidebar, and
the flood-zone summary in km².

**To quit:** close the browser tab, then type `.quit` in the terminal.
For a terminal session without the UI, use `scripts/lake.sh`.

## Prompt 2.6 — The same query, Matt's original

```sql
SELECT fld_zone, count(*) AS zones, round(sum(ST_Area(geometry)), 6) AS total_area
FROM lake.silver_fema_nfhl
GROUP BY fld_zone
ORDER BY zones DESC;
```

No transform, so `total_area` is in square degrees: fine for comparing
zones, but not a real area.

## Prompt 3 — The refresh drill

Close the UI first.

```
Rebuild data/silver/silver_census_tracts.parquet with the
02-write-optimal-geoparquet skill. You may overwrite the existing silver
file. Then:

/03-refresh-a-table — refresh silver_census_tracts
```

**Should happen:** the rebuilt file is identical to the old one, so the
refresh skill stops and asks. Reply:

```
Run the refresh anyway. This is a drill: the point is to see the
atomic swap and a new snapshot, even with identical data. Report
rows-before, rows-after and the new snapshot id.
```

Expect rows before and after to match (250), and one new snapshot.

## Prompt 4 — Break it on purpose

Close the UI first.

```
Write a deliberately broken version of the tracts silver file to
data/silver/ (keep only 10 rows), then refresh silver_census_tracts
from it with the skill. Then STOP — do not fix anything yet.
```

**Should happen:** the refresh succeeds as a commit, but the table drops
from 250 rows to 10. The catalog did its job; the data is wrong.
Nothing is lost: the previous snapshot still has every row.

## Prompt 5 — The undo button

Close the UI first.

```
/03-time-travel

silver_census_tracts is broken from that last refresh. Show me the
snapshot history, prove the previous snapshot still has 250 rows,
then roll the table back to it.
```

**Should happen:** the rollback runs as a new commit, the count is back
to 250, and the broken snapshot is still in the history.

Then put the silver file back in step with the lake:

```
Rebuild data/silver/silver_census_tracts.parquet from bronze with the
02-write-optimal-geoparquet skill. You may overwrite it. Then confirm
it has 250 rows and matches the lake table's contents. Don't refresh
the lake; it's already correct.
```

## Prompt 6 — Cold-test rehearsal (you, no agent)

Close the agent. Blank terminal. Attach DuckLake, register one table,
break it with a bad load, roll it back.

### My solution (from the Harris County run, the course example)

Use a separate practice catalog so the real lake's history stays clean.
From the repo root, with `mgis` active (`cold_test/` should be in
`.gitignore`):

```bash
mkdir -p cold_test
duckdb
```

```sql
-- Attach DuckLake as a new practice lake (created on first attach)
LOAD ducklake; LOAD spatial;
ATTACH 'ducklake:cold_test/practice.ducklake' AS practice (DATA_PATH 'cold_test/practice_lake/');

-- Register a table copied from silver
CREATE TABLE practice.silver_census_tracts AS
  SELECT * FROM read_parquet('data/silver/silver_census_tracts.parquet');

-- Check the count (1,115)
SELECT count(*) FROM practice.silver_census_tracts;

-- Break it with a bad load: replace the table with a subset of the data
CREATE OR REPLACE TABLE practice.silver_census_tracts AS
  SELECT * FROM read_parquet('data/silver/silver_census_tracts.parquet') LIMIT 10;

-- Check that it's broken (10) and look at the history
SELECT count(*) FROM practice.silver_census_tracts;
SELECT snapshot_id, snapshot_time FROM practice.snapshots();

-- Before rolling back, check the counts at each snapshot
SELECT count(*) FROM practice.silver_census_tracts AT (VERSION => 1);
SELECT count(*) FROM practice.silver_census_tracts AT (VERSION => 2);

-- Or compare the good snapshot with now, side by side
SELECT
  (SELECT count(*) FROM practice.silver_census_tracts AT (VERSION => 1)) AS rows_then,
  (SELECT count(*) FROM practice.silver_census_tracts) AS rows_now;

-- Roll back (adds a new commit; history is not rewritten)
CREATE OR REPLACE TABLE practice.silver_census_tracts AS
  SELECT * FROM practice.silver_census_tracts AT (VERSION => 1);

-- Checks: good version, bad load, and now (1,115 / 10 / 1,115)
SELECT
  (SELECT count(*) FROM practice.silver_census_tracts AT (VERSION => 1)) AS good_version,
  (SELECT count(*) FROM practice.silver_census_tracts AT (VERSION => 2)) AS bad_load,
  (SELECT count(*) FROM practice.silver_census_tracts) AS now;

-- The history: created, registered, bad load, rollback
SELECT snapshot_id, snapshot_time, changes FROM practice.snapshots();

.quit
```

## Prompt 7 — Proof and commit

```
Show me: the full snapshot history for the lake, annotated with one
human sentence per snapshot (setup, refresh, the break, the rollback).
Then commit and push:
- Stage everything except data/ and cold_test/. Show me git status first.
- Commit message: "DuckLake catalog: names, snapshots, one rollback survived"
- Push to origin main. If the push fails, stop and show me the error;
  don't retry or force.
```

**Should happen:** the annotated history is the proof post: setup, break,
and recovery. `.gitignore` keeps the catalog, lake and practice files out
of git.

---

## Without the agent

`scripts/03_build_datalake.sh` runs the same steps directly:

```bash
scripts/03_build_datalake.sh setup                              # Prompt 1
scripts/03_build_datalake.sh refresh silver_census_tracts       # Prompt 3
scripts/03_build_datalake.sh history
scripts/03_build_datalake.sh rollback silver_census_tracts <snapshot>   # Prompt 5: the snapshot to restore
scripts/03_build_datalake.sh expire --dry-run                   # what expiry would remove
scripts/03_build_datalake.sh expire                             # expire old snapshots, delete their files
```

`refresh` creates a table on its first load if it isn't in the lake yet.
`expire` reads `snapshot_retention_days` (30) from `configs/_lake.yaml`;
after it runs, time travel and rollback only reach back that far.

The script behaves differently from the skill in two places:

- **Prompt 3:** if the silver file hasn't changed since the last refresh,
  `refresh` skips it ("unchanged since snapshot N"). For the drill, use
  the skill, which can be told to refresh anyway.
- **Prompt 4:** `refresh` refuses a silver file with fewer than half the
  lake table's rows, so the 10-row file is stopped before anything is
  committed. To practice the break and the rollback, use the skill or the
  practice catalog in Prompt 6.

`refresh_lake.sh` in the repo root runs `refresh` for each nightly table,
then `expire`.
