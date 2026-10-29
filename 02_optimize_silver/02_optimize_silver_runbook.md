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
- `configs/_aoi.yaml` has `silver_crs` and `measure_crs` at the left
  margin.
- `data/silver/` exists.

---

## Prompt 0 — Prime

```
Read cards/02-card-geoparquet.md and list the seven decisions back to me
in one line each, with the starting value for each. Then tell me which
bronze files in data/bronze/ have a geometry column. Do not run anything.
```

**Should happen:** the card echoed accurately (this catches a model that
will later invent numbers). Ten bronze Parquet files: seven with
geometry (overture_buildings, fema_nfhl, census_tracts, tiger_counties,
usgs_gauge_locations, usace_nsi_structures, usgs_wbd_huc12) and three
without (usfs_wildfire, usgs_gauge_series_catalog, usgs_gauge_daily).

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

**Expect:** about the same size as bronze (−0.1%), about 3× faster on the
window (0.111 s → 0.039 s).

## Prompt 2 — CRS unification (census tracts)

```
/02-write-optimal-geoparquet

Optimize bronze_census_tracts. Config says native EPSG:4269, so this one
needs the transform to 4326.

- Drop geometry_bbox (ogr2ogr's bbox, in 4269) and build a new 4326 bbox.
- For the bronze timing query, transform the envelope into 4269.
- You may overwrite the existing silver file.

Show me the final command before running. Record the drop in the config
04 notes.
```

**Should happen:** the full template with `ST_Transform` and
`always_xy := true`.

**If the geometries land near (0, 0):** axis order went wrong. Confirm
`always_xy := true` survived into the command.

**Expect:** a small file that grows slightly (+21.7%), and a window query
so fast (0.028 s → 0.003 s) that it's within noise.

## Prompt 3 — The rest of the vectors

```
Optimize the remaining vector bronze files one at a time with the
02-write-optimal-geoparquet skill, in this order:
fema_nfhl (native 4269 — transform), tiger_counties (native 4269 —
transform), usgs_gauge_locations (native 4326), usace_nsi_structures
(native 4326), usgs_wbd_huc12 (native 4326)

One per task as the skill requires. Follow the skill's bbox rule for
each file. Verify table after each, then wait for me before starting
the next file.

For this batch, you may overwrite the existing silver file for each of
the five files; still show me each command and wait for my go before
running. Record any column drops or renames in that file's config notes.
```

**Should happen:** five more silver files. FEMA is the exception to "one
file, one skill run": bronze has one repeated `FLD_AR_ID`, which config
03's `silver: merge_duplicates_on` key merges. Only the script does that,
so build FEMA with `scripts/02_optimize_silver.sh fema_nfhl` (8,347 rows
in, 8,346 out).

- **Transform files (FEMA, counties):** ogr2ogr's
  `geometry_bbox` is dropped and a 4326 `bbox` is rebuilt.
- **No-transform files (gauges, NSI, HUC12):** the outward-rounding
  check runs first; at 0 rows outside, `geometry_bbox` is kept and
  renamed to `bbox`.
- **Small files (counties, gauges, HUC12):** expect noise. The point is
  the pattern, not the savings.

## Prompt 4 — The proof post

```
Build one summary table for all seven vector silver files: file, bronze size,
silver size, size change, bronze rows, silver rows, and the timed
windowed query on each pair. Bronze queries use each file's native CRS
and geometry column. DuckDB, show the commands first.
```

**Should happen:** rows identical everywhere except FEMA (one fewer after
the merge), large layers smaller and faster. Screenshot it.

**For the post:** mention that bronze runs an exact `ST_Intersects` and
silver a cheaper bbox check.

## Prompt 5 — Cold-test rehearsal (you, no agent)

Close the agent. Blank terminal. Take any vector file, produce sorted
GeoParquet with a bbox column, and show before/after on a windowed
query. The card is allowed — cards are your field manual and they're
always allowed. Memorizing commands is not the skill; making the seven
decisions quickly is.

### My solution (from the Harris County run, the course example)

From the repo root, with `mgis` active. Output goes to `cold_test/` so the
real silver files aren't touched (`mkdir -p cold_test` first), then
start `duckdb`.

```sql
LOAD spatial;

-- Look at the input: geometry column name and any existing bbox column
DESCRIBE SELECT * FROM read_parquet('data/bronze/bronze_fema_nfhl.parquet');

-- With a transform (FEMA is EPSG:4269). The two-argument ST_Transform
-- reads the source CRS from the bronze file; only the target is typed.
COPY (
  SELECT
    * EXCLUDE (geometry, geometry_bbox),
    ST_Transform(geometry, 'EPSG:4326', always_xy := true) AS geometry,
    struct_pack(
      xmin := ST_XMin(ST_Transform(geometry, 'EPSG:4326', always_xy := true)),
      ymin := ST_YMin(ST_Transform(geometry, 'EPSG:4326', always_xy := true)),
      xmax := ST_XMax(ST_Transform(geometry, 'EPSG:4326', always_xy := true)),
      ymax := ST_YMax(ST_Transform(geometry, 'EPSG:4326', always_xy := true))
    ) AS bbox
  FROM read_parquet('data/bronze/bronze_fema_nfhl.parquet')
  ORDER BY ST_Hilbert(
    ST_Transform(geometry, 'EPSG:4326', always_xy := true),
    {min_x: -95.96, min_y: 29.49, max_x: -94.91, max_y: 30.17}::BOX_2D
  )
) TO 'cold_test/sorted_fema_nfhl.parquet'
  (FORMAT PARQUET, COMPRESSION zstd, ROW_GROUP_SIZE 100000);

-- Without a transform (NSI is already EPSG:4326): no ST_Transform anywhere
COPY (
  SELECT
    * EXCLUDE (geometry_bbox),
    struct_pack(
      xmin := ST_XMin(geometry),
      ymin := ST_YMin(geometry),
      xmax := ST_XMax(geometry),
      ymax := ST_YMax(geometry)
    ) AS bbox
  FROM read_parquet('data/bronze/bronze_usace_nsi_structures.parquet')
  ORDER BY ST_Hilbert(
    geometry,
    {min_x: -95.96, min_y: 29.49, max_x: -94.91, max_y: 30.17}::BOX_2D
  )
) TO 'cold_test/sorted_nsi_structures.parquet'
  (FORMAT PARQUET, COMPRESSION zstd, ROW_GROUP_SIZE 100000);

-- Before/after on a windowed query (FEMA shown)
.timer on

SELECT count(*) FROM read_parquet('data/bronze/bronze_fema_nfhl.parquet')
WHERE ST_Intersects(geometry, ST_MakeEnvelope(-95.40, 29.70, -95.30, 29.80));

-- The bbox test is a fast first pass; for polygons it can include a few
-- extra shapes, so ST_Intersects gives the exact match
SELECT count(*) FROM read_parquet('cold_test/sorted_fema_nfhl.parquet')
WHERE bbox.xmin <= -95.30 AND bbox.xmax >= -95.40 AND bbox.ymin <= 29.80 AND bbox.ymax >= 29.70
  AND ST_Intersects(geometry, ST_MakeEnvelope(-95.40, 29.70, -95.30, 29.80));

.quit
```

Notes:

- The Hilbert box and the window are typed here because this is a
  hand-typed test; the skill and the script read the box from
  `_aoi.yaml`.
- The bronze query uses a degree window on FEMA's EPSG:4269 data, which is
  close enough at this scale. For a layer stored in feet or meters,
  transform the window into its CRS first, or the query returns 0 rows.
- Use `<=` and `>=` in the bbox test: strict `<` and `>` drop features
  sitting exactly on the window's edge.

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

---

## Without the agent

`scripts/02_optimize_silver.sh` writes the same silver files as the skill.
Run from the repo root with `mgis` active:

```bash
scripts/02_optimize_silver.sh fema_nfhl cold_test        # write to a test folder
scripts/02_optimize_silver.sh --force census_tracts      # overwrite data/silver/
scripts/02_optimize_silver.sh --force --if-changed census_tracts   # skip if bronze unchanged
scripts/02_optimize_silver.sh --force fema_nfhl          # also merges same-ID rows (config 03)
scripts/02_optimize_silver.sh --force usgs_gauge_daily   # a table: casts and sort from config 11
```

It reads the AOI and `silver_crs` from `configs/_aoi.yaml`, applies the
bbox rule, writes safely (the old file stays until the new one checks
out), and prints row counts, sizes and a timed windowed query.

For a table (no geometry), it casts and sorts by the `silver:` keys in
the layer's config instead, with no Hilbert sort, bbox or timed query.
