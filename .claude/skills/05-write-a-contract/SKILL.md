---
name: 05-write-a-contract
description: Write a data contract for one silver table as a plain YAML file - schema, CRS, geometry validity, extent bounds, freshness, row floor, and violation policy. Use when the user says "write a contract," "contract the census tracts," or "add promises to [table]." Interviews the user for the judgment calls; never invents a promise. One table per task.
---

Source: Matt Forrest, SpatialLab pipelines roadmap (https://forrest.nyc/go/spatial-lab/).
Adapted by Pamela Green to run for any area of interest (Rhode Island is the worked example).

# Write a Contract

A contract is a promise with tests. This skill writes the promise half:
one YAML file per table that a human can read in thirty seconds. The
tests half is 05-run-the-gate, which reads this file.

No new tools. The contract is to data quality what _aoi.yaml is to
coordinates: a declaration in exactly one place.

## Steps

1. Look at the real table first:
   ```bash
   duckdb -c "DESCRIBE SELECT * FROM read_parquet('data/silver/{table}.parquet'); SELECT count(*) FROM read_parquet('data/silver/{table}.parquet');"
   ```
   The schema section comes from what EXISTS, not from memory.
2. Ask the user the judgment calls — these are promises only they can
   make. Ask, don't default silently:
   - Row floor: what count would mean something upstream broke? (Rule of
     thumb to offer: ~80% of today's count.)
   - Freshness: how stale is too stale? (Nightly pipeline → 26 hours.)
   - Violation policy: should the gate quarantine offending rows for
     inspection, or is failing loudly enough?
3. Show the filled YAML. Wait for approval. Save as
   `contracts/{table}.yaml`.
4. Verify: run 05-run-the-gate once against the brand-new contract. A
   contract that fails on day one is wrong about reality — fix the
   contract, not the data.

## The contract template

```yaml
# Contract for one table. Every line here is a promise the gate tests
# nightly. If a promise stops being true on purpose, change it HERE.

table: silver_census_tracts
description: One human sentence on what this table promises downstream.

schema:                 # from DESCRIBE, pared to the columns consumers rely on
  required_columns:
    - {name: geometry, type: GEOMETRY}
    - {name: GEOID, type: VARCHAR}
    - {name: bbox, type: STRUCT}

geometry:
  crs: EPSG:4326        # the silver standard from week 2
  validity: required    # invalid polygons give wrong answers, not errors
  nulls: reject         # or: quarantine

extent:
  bbox: aoi             # from configs/_aoi.yaml — never typed coordinates
  tolerance_deg: 0.05   # a little slack for edge geometries

freshness:
  max_age_hours: 26     # nightly + slack; the promise that the pipeline ran

volume:
  min_rows: 200         # the "something upstream broke" floor (about 80% of today's 250)

on_violation: quarantine   # quarantine | halt — both stop the run;
                           # quarantine also saves offending rows to data/quarantine/
```

Rules for the fill-in:
- required_columns lists what downstream DEPENDS on, not every column.
  A contract over 40 columns nobody reads is a wish with extra steps.
- extent.bbox is always `aoi`: the box comes from configs/_aoi.yaml,
  so a contract inherits any change to the AOI for free.
- Numbers the user gave in step 2 go in verbatim. If they said "I don't
  know," use the offered rule of thumb and mark it with a comment:
  `# starting guess — revisit after a week of green runs`.

## This skill never

- Writes a contract without looking at the real table first
- Invents floors, ages, or policies without asking
- Contracts bronze (bronze is raw by design — promises start at silver)
- Does the enforcement — that's 05-run-the-gate