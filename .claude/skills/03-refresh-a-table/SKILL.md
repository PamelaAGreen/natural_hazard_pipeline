---
name: 03-refresh-a-table
description: Atomically reload one catalog table from its rebuilt silver file, creating a new snapshot. Use when the user says "refresh [table]," "reload the census tracts," "new data landed, update the lake," or after a week 1 pipeline plus week 2 optimization has produced a newer silver file. One table per task.
---

Source: Matt Forrest, SpatialLab pipelines roadmap (https://forrest.nyc/go/spatial-lab/).
Adapted by Pamela Green to run for any area of interest (Rhode Island is the worked example).

# Refresh a Table

The weekly rhythm once a catalog exists: pipelines rebuild bronze,
optimization rebuilds silver, and this skill swaps the new silver into
the lake as one atomic commit. Readers never see a half-loaded table;
the old version stays reachable as a snapshot.

## Steps

1. Confirm which table, and that its silver file is newer than the last
   refresh (check file modification time; if the silver file hasn't
   changed, say so and stop — refreshing identical data just makes
   noise in the snapshot history).
2. Get the current count and current snapshot id (verify block queries).
3. Show the refresh command, wait, run it.
4. Verify: new count, new snapshot, old snapshot still queryable.
   Report the three numbers and stop.

## The refresh command

```bash
duckdb -c "
LOAD ducklake; LOAD spatial;
ATTACH 'ducklake:data/catalog/groundwork.ducklake' AS lake (DATA_PATH 'data/lake/');
CREATE OR REPLACE TABLE lake.{table_name} AS
  SELECT * FROM read_parquet('data/silver/{table_name}.parquet');
"
```

That's the whole thing. CREATE OR REPLACE through the catalog is an
atomic swap: one commit, one new snapshot, no window where the table
is empty or partial. This single property is most of the reason the
catalog exists.

## Verify block

```bash
duckdb -c "
LOAD ducklake; LOAD spatial;
ATTACH 'ducklake:data/catalog/groundwork.ducklake' AS lake (DATA_PATH 'data/lake/');
SELECT count(*) AS rows_now FROM lake.{table_name};
SELECT snapshot_id, snapshot_time FROM lake.snapshots() ORDER BY snapshot_id DESC LIMIT 3;
SELECT count(*) AS rows_before FROM lake.{table_name} AT (VERSION => {previous_snapshot_id});
"
```

Report: rows before, rows after, and the delta with one sentence of
judgment. A refresh that gains a few rows after a new release is normal;
one that loses half its rows is a broken upstream file, and the right
move is to NOT panic — the old snapshot is still there, and
03-time-travel gets it back.

## This skill never

- Refreshes more than one table per task
- Reads from anywhere except the table's own data/silver/ file
- Expires or deletes old snapshots (that's a deliberate maintenance
  decision the user makes much later, not part of a refresh)