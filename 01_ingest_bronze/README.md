# 01 — Ingest Bronze

Land every source raw, with the simplest tool that works for each one,
described by one small YAML config per pipeline. Builds on the no-fuss
ingest kit from Matt Forrest's SpatialLab, extended with five sources of
my own for a flood-risk analysis. Matt's original kit is kept locally
for reference and is not in this repo.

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
`configs/_aoi.yaml` (Harris County, Texas), and every config says
`bbox: aoi`. Coordinates are never typed a second time.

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

All on the Harris County AOI.

| # | Layer | Source | Tool | Native CRS | Rows |
|---|---|---|---|---|---|
| 01 | overture_buildings (release 2026-10-21.0) | Overture Maps (S3) | duckdb | 4326 | 1,989,859 |
| 02 | hcad_parcels | Harris County Appraisal District | ogr2ogr | 2278 | 1,546,850 |
| 03 | fema_nfhl | FEMA National Flood Hazard Layer | curl + ogr2ogr | 4269 | 10,806 |
| 04 | census_tracts | Census TIGER | ogr2ogr | 4269 | 1,115 |
| 05 | usfs_wildfire | USFS Wildfire Risk to Communities | duckdb | table | 8 |
| 06 | tiger_counties | Census TIGER | ogr2ogr | 4269 | 8 |
| 09 | usgs_gauge_locations | USGS Water Data OGC API | ogr2ogr | 4326 | 158 |
| 10 | usgs_gauge_series_catalog | USGS Water Data OGC API | ogr2ogr | table | 576 |
| 11 | usgs_gauge_daily (2015 → today) | USGS Water Data OGC API (daily) | curl + ogr2ogr | table | 853,804 |
| 12 | usace_nsi_structures | USACE National Structure Inventory API | curl + ogr2ogr | 4326 | 1,948,768 |
| 13 | usgs_wbd_huc12 | USGS WBD ArcGIS REST | ogr2ogr | 4326 | 83 |
| 14 | mrlc_land_cover (2025) | MRLC Annual NLCD | curl + gdal_translate | Albers (WGS84) | 3396 × 2536 px |

01–06 are Matt's; 09–14 are mine. Matt's raster pipelines (Landsat heat,
nClimGrid) are left for later.

## Decisions for my layers

**USGS gauges (09, 10, 11).** USGS WaterServices retires between Nov
2026 and Feb 2027, so all three configs use the replacement OGC API
(`api.waterdata.usgs.gov/ogcapi/v1`). Geometry lives only in 09; the
other two are tables, so the points aren't repeated on every row.

- **09 locations:** the stream gauges (`site_type_code = 'ST'`) in the
  AOI, as points, read through GDAL's OAPIF driver.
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

They join on the full agency-prefixed ID, e.g. `USGS-08067500`: 11 and
10 to 09 on `monitoring_location_id = id`, and 11 to 10 on
`time_series_id`.

**NSI structures (12).** One API request with the AOI as a closed bbox
ring replaces the old per-county loop. The server rejects HEAD requests
(405), so GDAL can't stream the URL; curl downloads the `fmt=fs` feature
stream to `data/_tmp/`, then ogr2ogr reads it as GeoJSONSeq. 1.75 GB of
GeoJSON became a 195 MB GeoParquet. `val_struct` and `val_cont` are
modeled estimates, not market values.

**HUC12 watersheds (13).** The ArcGIS REST query uses an envelope with
`esriSpatialRelIntersects`, so every watershed touching the AOI comes
back whole, un-clipped. `huc12` stays text (leading zeros matter in New
England). `shape_Area` and `shape_Length` are computed in the service's
Web Mercator storage and are inflated about 1.325× at Houston's
latitude; use `areasqkm`.

**Land cover (14).** The NLCD `.tif` is deflated inside its 1.46 GB ZIP,
so it can't be windowed remotely; curl downloads it to `data/_tmp/`,
`gdal_translate` windows it to the AOI as a COG, and the ZIP is deleted
after the checks pass. The CRS is a custom Albers on WGS84, **not**
EPSG:5070 (NAD83). Categorical data: nearest-neighbor overviews only,
nodata 250, and the 16-class legend embedded in the `.tif`. Result:
2.3 MB.

## Lessons

- **Probe before you pull.** A read-only `ogrinfo -so` or `gdalinfo` on a
  tiny box confirms field names, CRS and paging before a big download.
  It caught NSI's real field names (`val_struct`, not `valstruct`) and
  MRLC's non-EPSG CRS.
- **Safe replace on reruns.** Write the new output to `data/_tmp/`,
  compare row count, CRS and fields against the existing bronze file,
  then replace it. HCAD's October release moved its geodatabase inside
  the ZIP, and the old path broke; the safe-replace pattern meant the
  good file was never at risk.
- **Sources change shape.** FEMA's portal URL redirects twice to a dated
  ZIP with no `.zip` in the original URL, so `/vsizip/` can't see it.
  It now downloads under FEMA's own filename (`48201C_20260517.zip`),
  which also records the release.
- **Overture removes old releases from S3.** The pinned `2026-08-19.0`
  disappeared, and the run failed with "No files found". The release
  stays pinned in config 01 on purpose, so data only changes when you
  decide; `01_ingest_bronze.sh latest` lists the releases still there,
  and a missing release now fails with a message naming the newest one.
  Moving from `2026-08-19.0` to `2026-10-21.0` added 4,222 buildings
  (+0.2%) with the same columns.
- **The same source usually gives the same file.** Re-landing unchanged
  data produced byte-identical files for most layers, which is what lets
  the script skip unchanged layers. API sources (the gauge series
  catalog) can change from day to day.
- **GDAL's OAPIF driver doesn't send every filter to the server.** For
  the daily values, `IN (...)` was filtered locally after downloading
  every parameter, and a date range went out as two open-ended
  `datetime=` parameters. Check the URL GDAL actually requests
  (`--debug on`) before trusting a filter.
- **Correct the config when the data disagrees.** FEMA turned out to be
  EPSG:4269 shapefiles, not 4326 geodatabase as first written.
- **`firmzone` is never null, but it isn't clean either.** 0.22% are
  empty strings (missing) and 0.24% are `AREA NOT INCLUDED`, which means
  outside FEMA's mapped area and is a real category. 1.78M of 1.95M
  structures are in zone X, outside the designated flood zones.
- **zsh doesn't split variables.** An unquoted `$PW` reached
  `gdal_translate` as one argument; read each AOI value into its own
  quoted variable.
- **Keep `data/`, `.DS_Store` and `.vscode` out of git.** A first
  push failed because `.venv` (later deleted) and `data/` were committed. 
  If a file was tracked before `.gitignore` listed it, `git rm --cached` untracks it.

## Not done here

Cleaning and type casting (silver), geometry repair (HCAD has 118 and
FEMA 16 invalid geometries), the NLCD raster's place in the silver layer,
Matt's Python raster pipelines (07, 08), and porting the AOI to Rhode
Island.
