---
name: 07-add-a-transform
description: Add a transform to the pipeline as a numbered SQL file - plain DuckDB SQL in transform/, run in order by transform.sh, writing derived tables into the lake. Use when the user says "add a transform," "build the parcel master," "derive a table," or "join X to Y as a new table." One transform per task; the user designs the table, the skill wires the convention.
---

Source: Matt Forrest, SpatialLab pipelines roadmap (https://forrest.nyc/go/spatial-lab/).
Adapted by Pamela Green to run for any area of interest (Rhode Island is the worked example).

# Add a Transform

Transforms are where derived truth gets built: tables made FROM other
tables. The convention is the whole tool: numbered SQL files, run in
order, every one idempotent by construction. No framework — dbt earns
its place at bigger scale, and when it arrives these files become
models almost line-for-line.

## The convention

```
transform/
├── 10_parcels_master.sql      # numbered: order is explicit
├── 20_parcels_by_tract.sql    # reads 10's output — higher number
└── transform.sh               # runs *.sql in order, stops on failure
```

Every file has one shape, which guarantees idempotency:

```sql
-- transform/10_parcels_master.sql
-- WHAT: one row per parcel, HCAD attributes + its census tract
-- WHY EACH SOURCE WINS: (survivorship — the user's words, recorded)
--   geometry: HCAD (authoritative boundaries)
--   tract_id: spatial join to census_tracts (point-on-surface)
CREATE OR REPLACE TABLE lake.parcels_master AS
SELECT ...
FROM lake.silver_hcad_parcels p
LEFT JOIN lake.silver_census_tracts t
  ON ST_Within(ST_PointOnSurface(p.geometry), t.geometry);
```

And transform.sh is fixed plumbing:

```bash
#!/bin/sh
set -e
for f in transform/[0-9]*.sql; do
  echo "--- $f ---"
  # the file's SQL goes inside -c: .read is a shell command, not SQL, and
  # does not parse inside a -c string
  duckdb -c "LOAD ducklake; LOAD spatial;
             ATTACH 'ducklake:data/catalog/groundwork.ducklake' AS lake (DATA_PATH 'data/lake/');
             $(cat "$f")"
done
```

## Steps

1. The user designs the table first: name, grain (one row per what?),
   columns, and — for any merged sources — which source wins each
   field and why. No design, no SQL. (Sound familiar? It's the
   contract interview pointed forward.)
2. Write the SQL file: header comments carrying their design verbatim,
   CREATE OR REPLACE, reads from lake tables only (never from files —
   silver files feed the lake; transforms live downstream of it).
3. Create transform.sh if missing. Wire `./transform.sh` into the
   nightly run AFTER refresh (ingest → optimize → gate → refresh →
   transform). Show the diff, wait.
4. Run it twice — the double-run habit from 07-make-it-idempotent is
   now reflex. Verify: grain check (count vs count distinct of the
   grain key — dupes mean the join fanned out), row count, two sample
   rows shown.

## The grain check (every transform, every time)

```sql
SELECT count(*) AS rows, count(DISTINCT acct) AS keys
FROM lake.parcels_master;
-- rows != keys means the join multiplied rows. That's a wrong answer
-- wearing a successful exit code. Fix the join, not the count.
```

## This skill never

- Designs the table (grain and survivorship are the user's judgment)
- Reads from data/ paths — transforms consume the lake by name
- Writes a transform without the header comments (the design IS the doc)
- Skips the grain check
