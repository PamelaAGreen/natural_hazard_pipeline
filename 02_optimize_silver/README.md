# 02 — Optimize Silver

Turn every vector bronze layer into an optimized silver layer: one CRS,
one sort order, and storage settings chosen deliberately, then prove the
improvement with numbers. Builds on the formats kit from Matt Forrest's
SpatialLab, extended to my own layers and the rules I settled along the
way. Matt's original kit is kept unedited for reference in
reference/matt_kit/.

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

- **Same bbox rule** as the skill (below), and the same CRS handling:
  the source CRS comes from the config, so the geometry is labelled the
  same way the skill labels it.
- **`--force`** overwrites an existing silver file. Without it, an
  existing file stops the script.
- **Safe write:** the new file is written next to the old one first and
  only moved into place when its row count matches bronze.
- **`--if-changed`** skips the layer when the bronze file isn't newer than
  the silver file, so the nightly run does no work on unchanged data.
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

Eight vector layers and one table, all on the Harris County AOI:

| Layer | Source | Native CRS | Geometry |
|---|---|---|---|
| overture_buildings | Overture Maps | 4326 | polygons |
| hcad_parcels | Harris County Appraisal District | 2278 | polygons |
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
- **Why:** the first Overture attempt rebuilt its bbox as full-precision
  doubles, which compressed about 3× worse and made silver 14% bigger
  than bronze. Overture and ogr2ogr both store float32-precision,
  outward-rounded values that compress well and are safe as a
  prefilter. On NSI, keeping the float32 bbox and sorting nearly halved
  that column.
- **Every layer follows the rule,** including gauge locations, which was
  first built with a rebuilt double bbox before the rule existed. It now
  keeps its float32 `geometry_bbox` renamed to `bbox` (recorded in
  config 09).

**One geometry column name:** HCAD's `Shape` is renamed to `geometry` in
silver, so every later step can assume one name. Recorded in config 02.

**CRS facts from bronze:** FEMA NFHL is EPSG:4269, not 4326 as the kit
assumes; HCAD is EPSG:2278 (Texas South Central, US feet). The
4269 → 4326 transform doesn't visibly move coordinates at this scale.

## Results

| Layer | Bronze size | Silver size | Size change | Rows | Bronze query | Silver query | Speedup |
|---|---|---|---|---|---|---|---|
| hcad_parcels | 277.4 MB | 270.3 MB | −2.6% | 1,546,850 | 0.570 s | 0.008 s | ~71× |
| overture_buildings | 231.4 MB | 231.5 MB | +0.04% | 1,985,637 | 0.442 s | 0.009 s | ~49× |
| usace_nsi_structures | 204.4 MB | 157.0 MB | −23.2% | 1,948,768 | 0.269 s | 0.005 s | ~54× |
| fema_nfhl | 61.5 MB | 49.0 MB | −20.4% | 10,806 | 0.172 s | 0.002 s | ~86× |
| census_tracts | 1.08 MB | 1.23 MB | +13.9% | 1,115 | 0.030 s | 0.001 s | ~30× |
| usgs_wbd_huc12 | 375 KB | 367 KB | −2.3% | 83 | 0.002 s | 0.001 s | noise |
| tiger_counties | 353 KB | 439 KB | +24.4% | 8 | 0.026 s | 0.001 s | ~26× |
| usgs_gauge_locations | 36.6 KB | 25.6 KB | −29.9% | 158 | 0.001 s | 0.001 s | noise |
| **Total** | **776.6 MB** | **709.9 MB** | **−8.6%** | | | | |

Rows match bronze exactly on every layer. Times are single runs on a
0.1° × 0.1° window over central Houston; anything under about 10 ms is
noise. Bronze runs an exact `ST_Intersects` and silver a cheaper bbox
check, so the speedup is partly the sort and partly the cheaper test.
Silver returns a few more rows in the window, as a bbox prefilter
should: it over-includes and never misses.

**Takeaway:** big unsorted sources shrink and get roughly 50–85× faster;
pre-sorted Overture holds even on size but still speeds up; tiny files
grow slightly or show noise.

**Since the first build** (the table above, Oct 18):

- **Overture** moved to release `2026-10-21.0`: 1,989,859 rows, bronze
  231.8 MB, silver 231.4 MB, ~54× faster.
- **Gauge locations** silver is now 23.1 KB, with the float32 bbox.
- **Gauge daily values** (Oct 24): 853,804 rows, bronze 20.0 MB, silver
  20.1 MB. Casting and sorting a table doesn't shrink it, and there's no
  spatial query to speed up; the gain is typed columns.
- **Geometry repair** (Oct 24): all six polygon layers rebuilt and
  refreshed. Invalid geometries went from 118 to 0 (HCAD) and 16 to 0
  (FEMA); the other four had none. Row counts unchanged, no empty
  geometries, every row now MULTIPOLYGON.

## Lessons

- **Pre-sorted sources hold even on size.** Overture already ships
  spatially sorted, so there was little left to gain on disk. The gain
  is query speed and even row groups. (Also noted on the card.)
- **Small files don't benefit, and that's fine.** Tracts and counties
  grew 14–24% even though the uncompressed data was identical; the
  likely cause is the Parquet writer (ogr2ogr vs. DuckDB), not the data
  or sort. Gauges and HUC12 "shrank" only because DuckDB writes less
  file overhead. Not worth tuning at a few hundred KB.
- **Check the bronze timing query's CRS.** A degree-based window run
  against HCAD's feet coordinates silently returns 0 rows. Transform the
  window into each bronze file's native CRS.
- **`.timer on` needs stdin.** DuckDB's dot commands don't work with
  `duckdb -c`, so the skill's timed query runs through a heredoc.
- **Give `ST_Transform` the source CRS.** Without it, DuckDB reads the CRS
  from the file and labels the result with a full EPSG:4326 definition
  instead of `OGC:CRS84`. The data is the same, but the column type
  differs, which would have changed four lake tables on the first nightly
  run. The script now gives the source CRS from the config, as the skill
  does.
- **The script and the skill must follow the same rules.** The first
  version of the script always rebuilt the bbox, so it would have made
  different silver files from the skill's. Testing all eight layers
  against the current silver files is what caught that.

## Not done here

Later silver steps: type casting (gauge location columns are text; the
daily values are cast) and FEMA `firmzone` cleanup.
