# 02 — Optimize Silver

Turn every vector bronze layer into an optimized silver layer: one CRS,
one sort order, and storage settings chosen deliberately, then prove the
improvement with numbers. Builds on the formats kit from
[Matt Forrest's SpatialLab (Modern GIS)](https://forrest.nyc/go/spatial-lab/),
extended to my own layers and the rules I settled along the way.

## What silver means here

Bronze is a raw carbon copy of each source, in its native CRS, and is
never touched. Silver is where opinions start:

- **One CRS:** everything unified to `silver_crs` from `configs/_aoi.yaml`
  (EPSG:4326). Area and distance math transforms to `measure_crs` from the
  same file inside the query, and the transformed geometry is never stored.
- **One sort order:** a Hilbert curve over the AOI box from
  `configs/_aoi.yaml`, so nearby features sit next to each other on disk.
- **One set of numbers:** ZSTD compression, 100,000-row row groups and a
  `bbox` column, all from `cards/02-card-geoparquet.md`. To change a
  number, edit the card, never the skill.
- **Valid polygons:** polygon layers are repaired with
  `ST_Multi(ST_CollectionExtract(ST_MakeValid(...), 3))`, so invalid
  polygons are fixed and every row is a MULTIPOLYGON, as Matt's original
  `optimize.sh` did. Rows are never dropped.

As with every number in the kit, these are tested starting points, not
hard rules. The results below show where they paid off on this data and
where they didn't.

## What's in here

```
02_optimize_silver/
├── README.md                          ← this overview, decisions, results
└── 02_optimize_silver_runbook.md      ← the prompts, in order
```

Used by this step (elsewhere in the repo):

- `.claude/skills/02-write-optimal-geoparquet/SKILL.md`: the fixed
  command template, the bbox rule and the verify block
- `cards/02-card-geoparquet.md`: the seven decisions and their numbers
- `configs/*.yaml`: each source's native CRS, plus notes recording any
  silver column changes
- `configs/_aoi.yaml`: the AOI box for the Hilbert sort, plus
  `silver_crs` and `measure_crs`
- `scripts/02_optimize_silver.sh`: the same step without the agent
- `optimize.sh` (repo root): the nightly step script, which calls
  `02_optimize_silver.sh --force --if-changed` for each nightly layer

## Running without the agent

`scripts/02_optimize_silver.sh <layer> [output_dir]` follows the same
rules as the skill, so its output matches the skill's silver files:

- **Same bbox rule** as the skill (below), and the same CRS handling,
  except where the source CRS comes from: the script reads it from the
  bronze file's own metadata, the skill from the config's `crs.native`.
- **`--force`** overwrites an existing silver file. Without it, an
  existing file stops the script.
- **Safe write:** the new file is written next to the old one first and
  only moved into place when its row count matches bronze.
- **`--if-changed`** skips the layer when the bronze file isn't newer than
  the silver file, so the nightly run does no work on unchanged data.
- **Same-ID rows:** if the layer's config has `silver: merge_duplicates_on`
  (FEMA uses `FLD_AR_ID`), rows that share that column are merged into one
  geometry with `ST_Union_Agg`, but only if all their other columns are
  identical; if they differ, the script stops and names the IDs. It prints
  how many IDs it merged, and silver has that many fewer rows than bronze.
  The script does this; the skill doesn't, so build FEMA with the script.
- **Tables:** when bronze has no geometry column, the script uses the
  `silver:` keys in the layer's config instead: `cast` (e.g.
  `"value:DOUBLE,time:DATE"`) and `sort` (a column list). Casts use
  `CAST`, so a value that won't convert fails the run. The file gets the
  same ZSTD and 100,000-row row groups, but no Hilbert sort, bbox or CRS,
  and no windowed timing test. A table without `silver:` keys stops with
  an error.

NSI is left out of the nightly run, because its bronze is only re-landed
by hand.

## Layers

Seven vector layers and one table, all on the Rhode Island AOI:

| Layer | Source | Native CRS | Geometry |
|---|---|---|---|
| overture_buildings | Overture Maps | 4326 | polygons |
| usace_nsi_structures | USACE National Structure Inventory | 4326 | points |
| fema_nfhl | FEMA National Flood Hazard Layer | 4269 | polygons |
| census_tracts | Census TIGER | 4269 | polygons |
| tiger_counties | Census TIGER | 4269 | polygons |
| usgs_gauge_locations | USGS Water Data | 4326 | points |
| usgs_wbd_huc12 | USGS Watershed Boundary Dataset | 4326 | polygons |

**usgs_gauge_daily** (table, no geometry): `value` → DOUBLE and
`time` → DATE, sorted by `monitoring_location_id, parameter_code,
statistic_id, time`, all from config 11's `silver:` keys.

Not in this step: usfs_wildfire and usgs_gauge_series_catalog (tables, no
geometry) and the NLCD land cover raster (a COG, not GeoParquet).

## Decisions

**The bbox rule** (now in SKILL.md):

- **Transform needed:** drop any existing bbox-style column (`bbox`,
  `geometry_bbox`, `Shape_bbox`) and rebuild `bbox` in 4326. A bbox in
  the native CRS is wrong after reprojection.
- **No transform:** run the outward-rounding check against the
  geometry's extent. If 0 rows fall outside their box, keep the values
  and rename the column to `bbox`. Otherwise, rebuild it as doubles.
- **Why** (from the Harris County run, the course example): the first
  Overture attempt rebuilt its bbox as full-precision doubles, which
  compressed about 3× worse and made silver 14% bigger than bronze. Overture and ogr2ogr both store float32-precision,
  outward-rounded values that compress well and are safe as a
  prefilter. On NSI, keeping the float32 bbox and sorting nearly halved
  that column.
- **Every layer follows the rule.** Here, Overture keeps its own `bbox`;
  NSI, HUC12 and the gauge locations keep their float32 `geometry_bbox`
  renamed to `bbox`; FEMA, tracts and counties are transformed, so their
  `geometry_bbox` is dropped and a 4326 `bbox` is rebuilt.

**One geometry column name:** silver always calls it `geometry`; the
script renames any other name (a File Geodatabase's `Shape`, for example).
None of this area's layers needed that.

**CRS facts from bronze:** FEMA NFHL, census tracts and TIGER counties
are EPSG:4269, not 4326 as the kit assumes. The 4269 → 4326 transform
doesn't visibly move coordinates at this scale.

## Results

From the Rhode Island build, 2026-10-29.

| Layer | Bronze size | Silver size | Size change | Rows | Bronze query | Silver query | Speedup |
|---|---|---|---|---|---|---|---|
| overture_buildings | 78.2 MB | 78.1 MB | −0.1% | 630,131 | 0.111 s | 0.039 s | ~3× |
| usace_nsi_structures | 53.2 MB | 43.0 MB | −19.3% | 500,844 | 0.062 s | 0.014 s | ~4× |
| fema_nfhl | 69.7 MB | 61.2 MB | −12.2% | 8,347 → 8,346 | 0.187 s | 0.124 s | ~1.5× |
| usgs_wbd_huc12 | 1.69 MB | 1.76 MB | +3.9% | 76 | 0.004 s | 0.003 s | noise |
| census_tracts | 507 KB | 617 KB | +21.7% | 250 | 0.028 s | 0.003 s | noise |
| tiger_counties | 73.1 KB | 74.4 KB | +1.7% | 5 | 0.026 s | 0.001 s | noise |
| usgs_gauge_locations | 57.3 KB | 43.5 KB | −24.0% | 507 | 0.002 s | <0.001 s | noise |
| **Total** | **203.5 MB** | **184.7 MB** | **−9.2%** | | | | |

Rows match bronze on every layer except FEMA, where silver has one fewer
(the merged same-ID pair). Times are single runs on a 0.1° × 0.1° window
at the centre of the AOI (−71.545, 41.505 to −71.445, 41.605); anything
under about 10 ms is noise. Bronze runs an exact `ST_Intersects` and
silver a cheaper bbox check, so the speedup is partly the sort and partly
the cheaper test. In this window both return the same rows (11,012
buildings, 6,923 structures, 316 flood zones, 16 gauge sites, 11 tracts,
7 watersheds, 2 counties); the silver query also ends with the exact
`ST_Intersects`.

**Takeaway:** the big layers shrink (NSI −19.3%, FEMA −12.2%) or hold even
(Overture −0.1%) and the windowed query runs about 1.5–4× faster; tiny
files grow slightly or show noise.

**Also in this build:**

- **FEMA same-ID merge.** Bronze has two rows with `FLD_AR_ID`
  `44007C_3901` (a normal polygon and a sliver). Silver merges them into
  one MultiPolygon, so FEMA has 8,346 rows against 8,347 in bronze.
- **Geometry repair.** FEMA has 14 invalid geometries in bronze (one of
  them is the large `44007C_3901` polygon, made valid by the merge, which
  is why the silver script counts 13); the other polygon layers have
  none. Silver has no invalid or empty geometries, and every row is a
  MULTIPOLYGON.
- **Gauge locations** are 507 sites after the tidal and coastal sites
  were added; silver is 43.5 KB with the float32 bbox.
- **Gauge daily values** are a table: 182,462 rows, bronze 4.26 MB,
  silver 4.28 MB. Casting and sorting doesn't shrink it, and there's no
  spatial query to speed up; the gain is typed columns.
- **Nightly:** in the nightly test run all seven silver files were
  skipped as up to date.

## Lessons

- **Pre-sorted sources hold even on size.** Overture already ships
  spatially sorted: silver is 0.1% smaller than bronze. The gain is
  query speed (about 3×) and even row groups. (Also noted on the card.)
- **Small files don't benefit, and that's fine.** Tracts grew 21.7% and
  counties 1.7% even though the uncompressed data was identical; the
  likely cause is the Parquet writer (ogr2ogr vs. DuckDB), not the data
  or sort. Gauges "shrank" (−24.0%) only because DuckDB writes less file
  overhead. Not worth tuning at a few hundred KB.
- **Check the bronze timing query's CRS.** A degree-based window run
  against a layer stored in feet or meters (a state plane CRS) silently
  returns 0 rows. Transform the window into each bronze file's native CRS.
- **`.timer on` needs stdin.** DuckDB's dot commands don't work with
  `duckdb -c`, so the skill's timed query runs through a heredoc.
- **Give `ST_Transform` the source CRS.** Without it, DuckDB reads the CRS
  from the file and labels the result with a full EPSG:4326 definition
  instead of `OGC:CRS84`. The data is the same, but the column type
  differs, which would have changed the lake tables of the transformed
  layers on the first nightly run. The script gives the source CRS it
  reads from the bronze file; the skill gives it from the config.
- **The script and the skill must follow the same rules.** (From the
  Harris County run, the course example.) The first version of the
  script always rebuilt the bbox, so it would have made different silver
  files from the skill's. Testing all eight layers against the current
  silver files is what caught that. (The FEMA merge is currently
  script-only.)

## Not done here

Later silver steps: type casting (gauge location columns are text; the
daily values are cast) and FEMA `firmzone` cleanup.
