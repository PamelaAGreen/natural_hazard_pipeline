---
name: 03-set-up-ducklake
description: One-time setup - create a DuckLake catalog and register the existing silver vector layers as named tables. Use when the user says "set up the catalog," "add ducklake," "catalog my silver layers," or "give my tables names." Runs once per repo; after this, everything queries tables by name instead of file paths.
---

Source: Matt Forrest, SpatialLab pipelines roadmap (https://forrest.nyc/go/spatial-lab/).

# Set Up DuckLake

The silver layer from week 2 is files at paths. This skill puts a
catalog over them: names, atomic commits, snapshots, time travel.
Vector tables only — rasters (COG/Zarr) stay as files; catalogs manage
tables, and that boundary is correct, not a limitation to fix.

## Steps

1. List the files in `data/silver/`. Confirm with the user which ones
   to register (default: all `silver_*.parquet` files).
2. Restate the plan: catalog file location, data location, table names
   (same as file names, minus `.parquet`). Wait for approval.
3. Run the setup command. Show it first.
4. Run the verify block. Report and stop.

## The setup command

```bash
duckdb -c "
INSTALL ducklake; LOAD ducklake;
INSTALL spatial;  LOAD spatial;
ATTACH 'ducklake:data/catalog/groundwork.ducklake' AS lake
  (DATA_PATH 'data/lake/');

CREATE TABLE lake.silver_overture_buildings AS
  SELECT * FROM read_parquet('data/silver/silver_overture_buildings.parquet');
-- one CREATE TABLE per silver file, same pattern, exact same names
"
```

Rules for the fill-in:
- One `CREATE TABLE lake.{name} AS SELECT * FROM read_parquet('data/silver/{name}.parquet')` line per confirmed file. Nothing else changes.
- Table names come from file names. Never rename, never "improve" a name.
- `data/catalog/` and `data/lake/` both belong in .gitignore (offer to add them if missing — that's in scope for setup).

## What just happened (say this in the report)

The catalog file at `data/catalog/groundwork.ducklake` is a small
database holding metadata: table names, schemas, snapshots, and pointers.
The data was copied into Parquet files under `data/lake/` that DuckLake
now manages. Your `data/silver/` files are untouched — they're the
build artifacts your pipeline produces; the lake is the managed layer
everything downstream reads. From now on, readers use names:

```sql
SELECT count(*) FROM lake.silver_overture_buildings;
```

## Verify block

```bash
duckdb -c "
LOAD ducklake; LOAD spatial;
ATTACH 'ducklake:data/catalog/groundwork.ducklake' AS lake (DATA_PATH 'data/lake/');
SHOW TABLES FROM lake;
SELECT snapshot_id, snapshot_time FROM lake.snapshots();
"
```

Then one count per table, compared against the silver file it came
from. Report as a table: name, file rows, lake rows (must match), plus
the snapshot list (setup creates the first snapshots — that's your
history starting).

## This skill never

- Registers rasters (tables only; say why if asked: COG and Zarr are
  managed by their own formats, not by table catalogs)
- Deletes or modifies anything in data/silver/ or data/bronze/
- Runs twice: if the catalog file already exists, stop and point the
  user at 03-refresh-a-table instead