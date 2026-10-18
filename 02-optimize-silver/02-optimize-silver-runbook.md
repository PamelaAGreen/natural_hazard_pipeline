# 02 — Optimize Silver: Runbook

The prompts, in order. See `README.md` in this folder for what silver
means, the decisions behind these prompts, and the results.

Rhythm: paste one prompt at a time, and don't move on until the current
one lands and its verify table checks out.

## Setup (once)

- Cards at the repo root: `cards/02-card-geoparquet.md` (plus the COG
  and Zarr cards). The skills read `cards/`, so the folder must be at the
  root, not inside a kit folder.
- Skill at `.claude/skills/02-write-optimal-geoparquet/SKILL.md`.
- `data/silver/` exists.

---

## Prompt 0 — Prime

```
Read cards/02-card-geoparquet.md and list the seven decisions back to me
in one line each, with the starting value for each. Then tell me which
bronze files in data/bronze/ have a geometry column. Do not run anything.
```

**Should happen:** the card echoed accurately (this catches a model that
will later invent numbers). Ten bronze Parquet files: eight with geometry
(overture_buildings, hcad_parcels, fema_nfhl, census_tracts,
tiger_counties, usgs_gauge_locations, usace_nsi_structures,
usgs_wbd_huc12) and two without (usfs_wildfire, usgs_gauge_timeseries).

## Prompt 1 — The easy one first (already 4326)

```
/02-write-optimal-geoparquet

Optimize bronze_overture_buildings. The config says native CRS is
EPSG:4326, so no transform. Output to data/silver/. You may overwrite
an existing silver file; silver is rebuildable from bronze. Show me the
command before running.
```

**Should happen:** the simple no-transform command, Hilbert bounds from
`_aoi.yaml`, ZSTD and 100k row groups from the card. Overture already
ships a `bbox` column, so the skill's bbox rule keeps it.

**Check yourself:** the `ORDER BY ST_Hilbert(...)` line uses the AOI box.

**Expect:** about the same size as bronze, ~50× faster.

## Prompt 2 — CRS unification (HCAD parcels)

```
/02-write-optimal-geoparquet

Optimize bronze_hcad_parcels. Config says native EPSG:2278, so this one
needs the transform to 4326.

- The geometry column is Shape. Rename it to geometry in silver:
  EXCLUDE (Shape) and output ST_Transform(Shape, ...) AS geometry. This
  is my explicit decision for consistency across silver.
- Drop Shape_bbox (ogr2ogr's bbox, in feet) and build a new 4326 bbox.
  Keep Shape_Length and Shape_Area.
- For the bronze timing query, transform the envelope into 2278 and
  use Shape.
- You may overwrite the existing silver file.

Show me the final command before running. Record the rename and drop
in the config 02 notes.
```

**Should happen:** the full template with `ST_Transform` and
`always_xy := true`.

**If the geometries land near (0, 0):** axis order went wrong. Confirm
`always_xy := true` survived into the command.

**Expect:** smaller and ~60–70× faster.

## Prompt 3 — The rest of the vectors

```
Optimize the remaining vector bronze files one at a time with the
02-write-optimal-geoparquet skill, in this order:
fema_nfhl (native 4269 — transform), census_tracts (native 4269 —
transform), tiger_counties (native 4269 — transform),
usgs_gauge_locations (native 4326), usace_nsi_structures (native 4326),
usgs_wbd_huc12 (native 4326)

One per task as the skill requires. Follow the skill's bbox rule for
each file. Verify table after each, then wait for me before starting
the next file.

For this batch, you may overwrite the existing silver file for each of
the six files; still show me each command and wait for my go before
running. Record any column drops or renames in that file's config notes.
```

**Should happen:** six more silver files.

- **Transform files (FEMA, tracts, counties):** ogr2ogr's
  `geometry_bbox` is dropped and a 4326 `bbox` is rebuilt.
- **No-transform files (gauges, NSI, HUC12):** the outward-rounding
  check runs first; at 0 rows outside, `geometry_bbox` is kept and
  renamed to `bbox`.
- **Small files (tracts, counties, gauges, HUC12):** expect noise. The
  point is the pattern, not the savings.

## Prompt 4 — The proof post

```
Build one summary table for all eight silver files: file, bronze size,
silver size, size change, bronze rows, silver rows, and the timed
windowed query on each pair. Bronze queries use each file's native CRS
and geometry column. DuckDB, show the commands first.
```

**Should happen:** rows identical everywhere, large layers smaller and
much faster. Screenshot it.

**For the post:** mention that bronze runs an exact `ST_Intersects` and
silver a cheaper bbox check.

## Prompt 5 — Cold-test rehearsal (you, no agent)

Close the agent. Blank terminal. Take any vector file, produce sorted
GeoParquet with a bbox column, and show before/after on a windowed
query. The card is allowed — cards are your field manual and they're
always allowed. Memorizing commands is not the skill; making the seven
decisions quickly is.

### My solution

```sql
-- TODO: add my command-line solution here
```

## Prompt 6 — Stretch (optional): one COG, one Zarr

```
Download one month of nClimGrid tmax manually, then:
/02-write-optimal-zarr — access pattern: zonal stats (all time, small windows)
```

```
Grab any GeoTIFF you have lying around, then:
/02-write-optimal-cog — I'll answer the card's questions when you ask
```

**Should happen:** the skills ask the card's decision questions before
touching anything. Answering them is the exercise.

## Prompt 7 — Commit and push

```
Commit and push the changes from this step:
- Stage only configs/, cards/, and .claude/skills/ files that changed.
  Nothing in data/.
- Commit message: "Silver layer: unified CRS, sorted GeoParquet"
- Show me git status before committing.
- Push to origin main. If the push fails, stop and show me the error;
  don't retry or force.
```
