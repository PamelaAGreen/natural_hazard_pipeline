---
name: 05-run-the-gate
description: Enforce the contracts - run the fixed DuckDB checks for every contract YAML, print one pass/fail table, quarantine offending rows, exit nonzero on any violation. Use when the user says "run the gate," "check the contracts," "validate silver," or before any lake refresh. Creates checks.sh once; after that it's one command.
---

Source: Matt Forrest, SpatialLab pipelines roadmap (https://forrest.nyc/go/spatial-lab/).
Adapted by Pamela Green to run for any area of interest (Rhode Island is the worked example).

# Run the Gate

Contracts without enforcement are wishes. This skill turns each
`contracts/*.yaml` into DuckDB queries using the fixed templates below,
and makes violations loud: a named rule, a quarantine file, and a
nonzero exit the nightly run obeys.

First run: create `checks.sh` from the structure below. Every run
after: just execute it. The script is fixed plumbing — if a check
needs to change, the CONTRACT changes, never the templates.

## The check templates (one query per clause)

For each contract file, substitute `{table}`, the contract's values,
and the AOI from `configs/_aoi.yaml`:

```sql
-- 1. SCHEMA: every required column present with the right type
SELECT column_name, column_type
FROM (DESCRIBE SELECT * FROM read_parquet('data/silver/{table}.parquet'));
-- compare against required_columns; any missing/mistyped = FAIL

-- 2. VALIDITY: zero invalid geometries allowed
SELECT count(*) AS invalid FROM read_parquet('data/silver/{table}.parquet')
WHERE NOT ST_IsValid(geometry);

-- 3. NULL GEOMETRY: per the contract's nulls policy
SELECT count(*) AS null_geoms FROM read_parquet('data/silver/{table}.parquet')
WHERE geometry IS NULL;

-- 4. EXTENT (also the de facto CRS check: survey-feet coordinates land
--    nowhere near the AOI in degrees, so a wrong CRS fails here loudly)
SELECT count(*) AS out_of_bounds FROM read_parquet('data/silver/{table}.parquet')
WHERE ST_XMin(geometry) < {aoi.west  - tol} OR ST_XMax(geometry) > {aoi.east  + tol}
   OR ST_YMin(geometry) < {aoi.south - tol} OR ST_YMax(geometry) > {aoi.north + tol};

-- 5. VOLUME: the something-broke floor
SELECT count(*) AS rows FROM read_parquet('data/silver/{table}.parquet');
-- rows < min_rows = FAIL

-- 6. FRESHNESS: checked in shell, not SQL — file age vs max_age_hours
--    find data/silver/{table}.parquet -mmin -$((26*60))
```

Quarantine (only when a row-level check fails and policy says quarantine):

```sql
COPY (SELECT * FROM read_parquet('data/silver/{table}.parquet')
      WHERE NOT ST_IsValid(geometry) OR geometry IS NULL
         OR {extent conditions})
TO 'data/quarantine/{table}_{date}.parquet' (FORMAT PARQUET);
```

A contract with no top-level `geometry:` section describes a table with
no geometry column. For it, checks 2, 3 and 4 (validity, null geometry,
extent) and the quarantine copy are skipped and reported `SKIP`; schema,
volume and freshness still run. A contract with a `geometry:` section
runs all six checks, as before.

## checks.sh structure

```
for each contracts/*.yaml:
    run checks 1-6; if the contract has no geometry: section,
        print checks 2-4 as SKIP instead of running them
    print:  table | check | expected | actual | PASS/FAIL/SKIP
    on any FAIL: write quarantine file if policy says so (geometry
        contracts only), set EXIT=1
print the summary table
exit $EXIT          # nonzero stops the nightly run at the gate
```

Plain shell + duckdb. No Python, no packages. Readable > clever: a
learner should be able to open checks.sh and see their contract's
promises as queries.

## The report (every run, same shape)

- One table: every contract × every check, PASS/FAIL/SKIP with the numbers
  (SKIP = the check does not apply to a table with no geometry)
- On failure: the named rule ("silver_census_tracts: volume — expected ≥ 900, got 10"),
  the quarantine path if written, and the sentence that matters:
  "the gate stopped the run; the lake was never touched."
- All green: one line, no ceremony.

## This skill never

- Edits a contract to make a failing check pass (fixing reality's
  description is the user's call, made in the contract file)
- Deletes or "cleans" data — quarantine copies, never removes
- Skips a contract because it's inconvenient: every contracts/*.yaml
  runs, every time