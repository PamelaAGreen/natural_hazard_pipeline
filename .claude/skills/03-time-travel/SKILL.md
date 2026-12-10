---
name: 03-time-travel
description: Inspect snapshot history, query a table as it was at a past snapshot, and roll a table back to a previous state. Use when the user says "what changed," "show snapshots," "query as of," "the refresh broke it," or "roll back [table]." The undo button the catalog bought us.
---

Source: Matt Forrest, SpatialLab pipelines roadmap (https://forrest.nyc/go/spatial-lab/).

# Time Travel and Rollback

Every commit to the lake created a snapshot. This skill reads that
history, queries the past, and — when a load went wrong — puts a table
back the way it was. Nothing here modifies bronze or silver files;
we're only moving the catalog's pointer to truth.

## Steps

1. Always start by showing the history (first verify query). Snapshot
   ids and times, newest first. Let the user point at the one they mean.
2. For "what changed": run the comparison queries between the two
   snapshots they name. Counts first; column-level diffs only if asked.
3. For rollback: state clearly what will happen — the table's CURRENT
   state becomes another snapshot too, so a rollback is never
   destructive, it's one more commit that happens to restore old
   contents. Then show the command, wait, run, verify.

## The queries

History:
```sql
LOAD ducklake; LOAD spatial;
ATTACH 'ducklake:data/catalog/groundwork.ducklake' AS lake (DATA_PATH 'data/lake/');
SELECT snapshot_id, snapshot_time FROM lake.snapshots() ORDER BY snapshot_id DESC;
```

Query the past (never modifies anything):
```sql
SELECT count(*) FROM lake.{table_name} AT (VERSION => {snapshot_id});
```

Compare two snapshots:
```sql
SELECT
  (SELECT count(*) FROM lake.{table_name} AT (VERSION => {old_id})) AS rows_then,
  (SELECT count(*) FROM lake.{table_name}) AS rows_now;
```

Rollback (restore a past state as a new commit):
```sql
CREATE OR REPLACE TABLE lake.{table_name} AS
  SELECT * FROM lake.{table_name} AT (VERSION => {snapshot_id});
```

The rollback pattern is deliberately the portable one: recreate-from-
the-past works on any DuckLake version and reads exactly like what it
does. If a newer DuckLake ships a dedicated rollback call, the user can
adopt it later; nothing here breaks.

## Verify block (after any rollback)

```sql
SELECT count(*) AS rows_now FROM lake.{table_name};
SELECT snapshot_id, snapshot_time FROM lake.snapshots() ORDER BY snapshot_id DESC LIMIT 3;
```

Report: current count matches the snapshot you restored, and the
history shows the rollback as the newest snapshot — the past wasn't
rewritten, a new commit restored it. That distinction is the whole
mental model, so say it every time.

## This skill never

- Expires, deletes, or compacts snapshots (deliberate maintenance, not
  recovery — and never bundled into a panicked rollback)
- Rolls back more than one table per task
- Touches files in data/silver/ or data/bronze/ — this is catalog-
  pointer surgery only