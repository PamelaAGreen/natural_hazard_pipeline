# 01 — Ingest Bronze

Land every source raw, with the simplest tool that works for each one,
described by one small YAML config per pipeline. Builds on the no-fuss
ingest kit from [Matt Forrest's SpatialLab (Modern GIS)](https://forrest.nyc/go/spatial-lab/),
extended with five sources of my own for natural hazard analysis.

## The idea

Every pipeline is a YAML file a human can read: where the data comes
from, what filter applies, where it lands. Two agent skills turn a
config into a working command: `01-add-a-pipeline` writes the config,
`01-run-a-pipeline` runs it. Adding a source means writing a config, not
a script. To run a new source without the agent too, it also needs a
function in `scripts/01_ingest_bronze.sh`.

**Bronze is a raw carbon copy.** Each layer lands in its native CRS, with
its fields as delivered: no reprojection, no column drops, no cleaning.
That all happens in silver (see `02_optimize_silver/`).

**The AOI lives in one place.** The bounding box is defined once, in
`configs/_aoi.yaml` (Rhode Island, computed from the TIGER county
boundaries), and every config says `bbox: aoi`. The state and county
codes live there too: configs that filter by county use the tokens
`{state_fips}`, `{county_fips}` and `{county_fips3}`, filled in from
`_aoi.yaml`. Coordinates and codes are never typed a second time.

## What's in here

```
01_ingest_bronze/
├── README.md                        ← this overview, layers, lessons
└── 01_ingest_bronze_runbook.md      ← the prompts, in order
```

Used by this step (elsewhere in the repo):

- `CLAUDE.md` → `rules/01-rules.md`: the agent rules, plus the
  environment rule (run commands with `mamba run -n mgis`)
- `.claude/skills/01-add-a-pipeline/` and `01-run-a-pipeline/`
- `configs/`: `_template.yaml`, `_aoi.yaml`, and one config per source
- `scripts/01_ingest_bronze.sh`: lands every layer without the agent
  (`list`, `all`, `<layer>`, plus `latest`, `themes`, `describe` and
  `preview` for Overture), reading every value from the configs
- `ingest.sh` (repo root): the nightly step script, which calls
  `01_ingest_bronze.sh` for each nightly layer

## Running without the agent

`scripts/01_ingest_bronze.sh` uses the same command that worked for each
layer, with every URL, filter and path read from its config and the AOI
from `_aoi.yaml`. For every layer it:

- **Writes to `data/_tmp/` first,** checks the new file has rows (and, for
  rasters, opens and passes the config's checklist), and only then
  replaces the bronze file. A failure leaves the existing file untouched.
  Its temp files go to `data/_tmp/failed/<timestamp>/`, as does any
  leftover a later run finds, so a failed night never blocks the next.
- **Keeps the old file if the new one is byte-identical,** so its
  timestamp doesn't change and the later steps know there's nothing new.
- **Logs** the date, layer, row count (or pixel size) and native CRS to
  `data/bronze/ingest_bronze.log`, marking unchanged runs.
- **Sends `USGS_API_KEY`** to the USGS Water Data API (09, 10, 11). It
  comes from the environment or, if that's not set, from the one
  `USGS_API_KEY=` line of `.env` in the repo root (the file is never
  sourced). Copy `.env.example` to `.env` and add your key; `.env` is
  gitignored. Without a key, the API allows only a few requests an hour.

Configs 07 and 08 (Matt's Python rasters) are listed but not run; they
need extra packages and fixes first.

## Tools

Three binaries, all in the `mgis` mamba environment: `ogr2ogr` / GDAL
(vector and raster), `duckdb` (the CLI, installed as `duckdb-cli`; the
`duckdb` package alone is only the Python bindings), and `curl` for
large downloads.

Create the environment with `mamba env create -f environment.yml`.

## Layers

All on the Rhode Island AOI (state 44, five counties; the box in
`configs/_aoi.yaml`). Rows are from the first Rhode Island build,
2026-10-29. Layers 12, 13 and 14 are run by hand, not nightly.

*Update 2026-12-23: the Overture pin moved to release 2026-12-16.0 (634,530
rows) after 2026-10-21.0 was removed from S3, and configs 16 (USA Structures)
and 17 (Census cartographic boundary counties) were added by hand; see
[`10_web_map/`](../10_web_map/).*

| # | Layer | Source | Tool | Native CRS | Rows | Approx. time |
|---|---|---|---|---|---|---|
| 01 | overture_buildings (release 2026-10-21.0) | Overture Maps (S3) | duckdb | 4326 | 630,131 | 1.5 min |
| 03 | fema_nfhl (one ZIP per county) | FEMA National Flood Hazard Layer | curl + ogr2ogr + duckdb | 4269 | 8,347 | 1–2 min |
| 04 | census_tracts | Census TIGER | ogr2ogr | 4269 | 250 | 1 s |
| 05 | usfs_wildfire | USFS Wildfire Risk to Communities | duckdb | table | 5 | 1 s |
| 06 | tiger_counties | Census TIGER | ogr2ogr | 4269 | 5 | 6 s |
| 09 | usgs_gauge_locations | USGS Water Data OGC API | ogr2ogr | 4326 | 507 | 4 s |
| 10 | usgs_gauge_series_catalog | USGS Water Data OGC API | ogr2ogr | table | 391 | 2 s |
| 11 | usgs_gauge_daily (2015 → today) | USGS Water Data OGC API (daily) | curl + ogr2ogr | table | 182,462 | 3 s nightly; up to 1 min for the first full download |
| 12 | usace_nsi_structures | USACE National Structure Inventory API | curl + ogr2ogr | 4326 | 500,844 | up to 1 min |
| 13 | usgs_wbd_huc12 | USGS WBD ArcGIS REST | ogr2ogr | 4326 | 76 | 5 s when the service answers; one attempt took 52 s before failing with a 504 |
| 14 | mrlc_land_cover (2025) | MRLC Annual NLCD | curl + gdal_translate | Albers (WGS84) | 3100 × 3940 px | not timed |

**About the times.** They are approximate, rounded from timestamps on
2026-10-29, and they include the download. The nightly layers come from
one clean pass of the nightly flow, where every layer is re-downloaded and
the unchanged file is kept: about 165 seconds for the whole ingest (the
FEMA download took 66 s in that pass and 109 s in the one before).
`ingest_bronze.log` records only when each layer finished, and the first
build ran one command at a time with pauses between them, so its gaps are
only upper bounds: the two "up to 1 min" figures are those gaps. The NSI
download size and the land cover time weren't recorded in this build; they
will be on the next by-hand run.

01 and 03–06 are Matt's; 09–14 are mine. Matt's raster pipelines (Landsat heat,
nClimGrid) are left for later.

## Decisions for my layers

**USGS gauges (09, 10, 11).** USGS WaterServices retires between Nov
2026 and Feb 2027, so all three configs use the replacement OGC API
(`api.waterdata.usgs.gov/ogcapi/v1`). Geometry lives only in 09; the
other two are tables, so the points aren't repeated on every row.

- **09 locations:** the monitoring locations in the AOI whose site type
  is `ST` (stream), `OC` (ocean) or one of their subtypes (`ST-TS` tidal
  stream, `OC-CO` coastal), as points, read through GDAL's OAPIF driver:
  475 + 4 + 1 + 27 = 507 sites. The tidal and coastal sites are in
  because daily values exist for them; with `ST` alone, 4 of the 47
  sites in the daily values had no location row.
- **10 series catalog:** one row per series (a parameter and statistic
  at one site) for discharge and gage height (`00060`, `00065`), also
  through OAPIF, with geometry dropped (`-nlt NONE`). Renamed from
  "gauge time series": it lists the series, it doesn't hold their values.
- **11 daily values:** one row per day per series, from 2015 to today.
  OAPIF can't send this collection's filters to the server (see Lessons),
  so the script curls the items URL directly: one request per year per
  parameter, failing the run if a response has a `next` link (more rows
  than one page). Nightly, it re-downloads the last 90 days and replaces
  them on `(time_series_id, time)`, because recent values are provisional
  and get revised. Moving the config's start date earlier backfills the
  missing years on the next run. `value` and `time` arrive as text;
  silver casts them.

They join on the full agency-prefixed ID, e.g. `USGS-01118500`: 11 and
10 to 09 on `monitoring_location_id = id`, and 11 to 10 on
`time_series_id`.

**NSI structures (12).** One API request with the AOI as a closed bbox
ring replaces the old per-county loop. The server rejects HEAD requests
(405), so GDAL can't stream the URL; curl downloads the `fmt=fs` feature
stream to `data/_tmp/`, then ogr2ogr reads it as GeoJSONSeq. The result
is a 53.2 MB GeoParquet of 500,844 structures. The size of the download
isn't recorded for Rhode Island yet; it will be on the next by-hand run.
`val_struct` and `val_cont` are modeled estimates, not market values.

**HUC12 watersheds (13).** The ArcGIS REST query uses an envelope with
`esriSpatialRelIntersects`, so every watershed touching the AOI comes
back whole, un-clipped. `huc12` stays text (leading zeros matter in New
England). `shape_Area` and `shape_Length` are computed in the service's
Web Mercator storage and are inflated, more the further north you are
(area by about 1/cos²(latitude)); use `areasqkm`. Rhode Island has 76
watersheds, some reaching well past the AOI box. The service answers
HTTP 504 now and then to one big request, so the query is paged (25
features per request, ordered by `objectid`), GDAL retries a failed
page three times, and the run fails unless the landed rows equal the
service's own count. WBD is no longer updated, so this layer is run by
hand, not nightly.

**Land cover (14).** The NLCD `.tif` is deflated inside its 1.46 GB ZIP,
so it can't be windowed remotely; curl downloads it to `data/_tmp/`,
`gdal_translate` windows it to the AOI as a COG, and the ZIP is deleted
after the checks pass. The CRS is a custom Albers on WGS84, **not**
EPSG:5070 (NAD83). Categorical data: nearest-neighbor overviews only,
nodata 250, and the 16-class legend embedded in the `.tif`. Result:
2.7 MB (2,673,544 bytes, 3100 × 3940 pixels). 15 of the 16 legend
classes are present in the window (there is no 12, Perennial Ice/Snow).
Rhode Island is far from
the projection's central meridian, so the window is tilted in lon/lat;
the coverage check is done in the raster's own CRS, not against a
lon/lat outline of its corners.

## Optional local layers: parcels

Parcels have no national source, and Rhode Island has no free statewide
layer, so this area runs without them: there is no parcels config,
contract or table. To add a parcels layer for another area, or from a
local source you have access to:

1. Write a config named `parcels` (so bronze is `bronze_parcels.parquet`
   and the silver table is `silver_parcels`) with the `01-add-a-pipeline`
   skill. Land it raw, in its native CRS (parcels are usually in a state
   plane CRS in feet).
2. If the source is a ZIP with a File Geodatabase inside, use the
   `land_zip_gdb` function in `scripts/01_ingest_bronze.sh`. It downloads
   the ZIP into `data/_tmp/` with the `download` helper and reads
   `/vsizip/<zip>/<gdb_path>` with ogr2ogr, taking `url`, `gdb_path` and
   `layer` from the config's `source:` section. It isn't wired to a
   layer: add a line for `parcels` to `method_for`
   (`parcels) echo "land_zip_gdb|curl ZIP to data/_tmp, ogr2ogr from the .gdb" ;;`).
   Silver renames a geometry column called `Shape` to `geometry`.
3. Add one line each to `ingest.sh` (`scripts/01_ingest_bronze.sh parcels`),
   `optimize.sh` (`scripts/02_optimize_silver.sh --force --if-changed parcels`)
   and `refresh_lake.sh` (`scripts/03_build_datalake.sh refresh silver_parcels`).
4. Build it once by hand: ingest, optimize, then `refresh` (which creates
   the lake table the first time).
5. Write its contract with `/05-write-a-contract` before the next gate run.

## Lessons

- **Probe before you pull.** A read-only `ogrinfo -so` or `gdalinfo` on a
  tiny box confirms field names, CRS and paging before a big download.
  It caught NSI's real field names (`val_struct`, not `valstruct`) and
  MRLC's non-EPSG CRS.
- **Safe replace on reruns.** Write the new output to `data/_tmp/`,
  compare row count, CRS and fields against the existing bronze file,
  then replace it. A failed run, such as the HUC12 service's 504 on the
  first Rhode Island try, leaves the good file untouched and its temp
  files in `data/_tmp/failed/`.
- **Sources change shape.** FEMA's portal URL redirects twice to a dated
  ZIP with no `.zip` in the original URL, so `/vsizip/` can't see it.
  It now downloads under FEMA's own filename (`44007C_20260622.zip`),
  which also records the release, one ZIP per county. All five download
  first, each becomes its own file, and the run checks that the columns
  match and that `FLD_AR_ID` is never NULL or shared between counties
  before writing one bronze file. One ID repeats inside Providence County
  (`44007C_3901`, two rows with different geometry); bronze keeps both and
  logs it, and silver merges them.
- **Overture removes old releases from S3.** The pinned `2026-08-19.0`
  disappeared, and the run failed with "No files found". The release
  stays pinned in config 01 on purpose, so data only changes when you
  decide; `01_ingest_bronze.sh latest` lists the releases still there,
  and a missing release now fails with a message naming the newest one.
  In Rhode Island, moving from `2026-09-23.1` to `2026-10-21.0` changed
  nothing in the AOI: both releases have 630,131 buildings with the same
  IDs and the same 26 columns (`2026-09-23.0` has the same count).
- **The same source usually gives the same file.** In the first
  nightly-style run in Rhode Island, seven of the eight nightly layers
  came back byte-identical; the gauge series catalog changed once and was
  identical on the second pass. That is what lets the script skip
  unchanged layers.
- **GDAL's OAPIF driver doesn't send every filter to the server.** For
  the daily values, `IN (...)` was filtered locally after downloading
  every parameter, and a date range went out as two open-ended
  `datetime=` parameters. Check the URL GDAL actually requests
  (`--debug on`) before trusting a filter.
- **Correct the config when the data disagrees.** FEMA turned out to be
  EPSG:4269 shapefiles, not 4326 geodatabase as first written.
- **`firmzone` is never null, but it isn't entirely clean.** 49 of
  500,844 structures (0.01%) have an empty string, which means missing.
  No row says `AREA NOT INCLUDED` here; where it appears it means outside
  FEMA's mapped area and is a real category. 483,217 structures (96.5%)
  are in zone X, outside the designated flood zones; the next largest are
  AE (14,137), VE (2,625) and A (809).
- **Check the join before trusting a filter.** With
  `site_type_code = 'ST'`, 4 of the 47 sites in the daily values had no
  location row (two tidal streams, one coastal, one ocean). Widening the
  filter fixed it.
- **A check can be wrong, not the data.** The land-cover coverage check
  failed at first because it compared the AOI box with a straight-line
  outline of a tilted raster. Projected into the raster's own CRS, the
  AOI boundary sat inside its bounds, 3 to 29 m from the edge.
- **zsh doesn't split variables.** An unquoted `$PW` reached
  `gdal_translate` as one argument; read each AOI value into its own
  quoted variable.
- **Keep `data/`, `.DS_Store` and `.vscode` out of git.** A first
  push failed because `.venv` (later deleted) and `data/` were committed. 
  If a file was tracked before `.gitignore` listed it, `git rm --cached` untracks it.

## Not done here

Cleaning and type casting (silver), geometry repair (the FEMA layer has
14 invalid geometries in bronze, the other polygon layers none), the NLCD
raster's place in the silver layer, and Matt's Python raster pipelines
(07, 08).
