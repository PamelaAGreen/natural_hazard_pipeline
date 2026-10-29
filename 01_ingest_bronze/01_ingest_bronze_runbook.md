# 01 — Ingest Bronze: Runbook

The prompts, in order. See `README.md` in this folder for the layers,
the decisions behind these prompts, and the lessons.

Rhythm: paste one prompt at a time, and don't move on until the current
one lands. Check every command against the config and `_aoi.yaml` before
approving it.

## Setup (once)

- `CLAUDE.md` at the repo root imports the rules (`@rules/01-rules.md`)
  and adds the environment rule: commands Claude runs use
  `mamba run -n mgis`, and that prefix is never written into files.
- Skills at `.claude/skills/01-add-a-pipeline/SKILL.md` and
  `.claude/skills/01-run-a-pipeline/SKILL.md`.
- Configs in `configs/`, including `_template.yaml` and `_aoi.yaml`.
- `.gitignore` lists `.venv/`, `data/`, `.DS_Store` and `.env`.
- For the USGS layers (09, 10, 11): copy `.env.example` to `.env` and add
  a free USGS API key after `USGS_API_KEY=`.
- `duckdb-cli` installed in `mgis`
  (`mamba install -n mgis -c conda-forge duckdb-cli`).

---

## Part A — Matt's pipelines

## Prompt 0 — Prime the session

```
Read CLAUDE.md and list the rules back to me, one line each. Then list
every file in configs/ and tell me which tool each pipeline uses. Do not
run anything.
```

**Should happen:** the rules echoed, every config listed with its tool.
**If not:** the rules or configs aren't where Claude can see them. Fix
the file locations first.

## Prompt 1 — Scaffold

```
Create the directories data/bronze, data/bronze/rasters and data/_tmp.
Nothing else. Show me the plan first.
```

**Should happen:** a short plan, then the directories. Decline anything
extra (Makefiles, scripts).

## Prompt 2 — Overture buildings

```
/01-run-a-pipeline configs/01_overture_buildings.yaml
```

**Should happen:** it reads the config and `_aoi.yaml`, shows the full
DuckDB command with real coordinates, and waits. Check the bbox numbers
against `_aoi.yaml` yourself. Expect 630,131 rows for Rhode Island
(release 2026-10-21.0).
**If not:** invented column names or a hand-typed bbox → reject: "rebuild
the command from the config."
**If it fails with "No files found":** Overture has removed the release
pinned in config 01. Run `scripts/01_ingest_bronze.sh latest` to see the
releases still on S3, then update the release in config 01's
`source.url` on purpose. A new release may change the building count (in
Rhode Island, `2026-09-23.1` and `2026-10-21.0` both have 630,131).

## Prompt 3 — Parcels (optional)

Skipped for Rhode Island: there is no free statewide parcels source, so
this area runs without a parcels layer. For an area that has one, use
this prompt:

```
Use the 01-add-a-pipeline skill to create a config named parcels (the
next free number, for example configs/NN_parcels.yaml; the silver table
will be silver_parcels). YAML only. Source: <the parcels download URL>.
If it is a ZIP with a File Geodatabase inside, use the land_zip_gdb
method in scripts/01_ingest_bronze.sh, with url, gdb_path and layer
from the config, and add the layer's line to method_for. Land it raw,
in its native CRS, with no -t_srs. Show me the config and the command
before running anything.
```

**Should happen:** a short plan, the config for review, then the full
command with `url`, `gdb_path` and `layer` read from the config and no
`-t_srs` (bronze lands raw). Nothing runs until you approve it.
**If the path inside the ZIP fails:** check `gdb_path` with `unzip -l`
and fix it in the config, not the command.

## Prompt 4 — The remaining vector pipelines

```
Run configs 03, 04, 05 and 06 in order using the 01-run-a-pipeline
skill (03 downloads one ZIP per county, so run it with
`scripts/01_ingest_bronze.sh fema_nfhl`). One at a time, show me each
command before running, stop on any failure. Row counts after each. Use
the same safe-replace pattern as the other layers for any file that
already exists.
```

**Should happen:** FEMA flood zones (8,347 rows from the five county
ZIPs), tracts (250), wildfire (5 rows), counties (5 rows). The FEMA run
fails if a county's columns differ or `FLD_AR_ID` is NULL or shared
between counties; the one repeat inside Providence (`44007C_3901`)
passes and is logged.
**If FEMA fails to open:** its portal URL redirects to a dated ZIP with
no `.zip` in the URL. Download it with curl to `data/_tmp/` under FEMA's
own filename, find the path inside with `unzip -l`, and record the
release date in a first-run line.

---

## Part B — My pipelines

The pattern for each: `01-add-a-pipeline` writes the config (YAML only,
no scripts) after a read-only probe, I review it, then
`01-run-a-pipeline` runs it. Commit each config after it's saved.

## Prompt 5 — USGS gauge locations (09)

```
Use the 01-add-a-pipeline skill to create
configs/09_usgs_gauge_locations.yaml. YAML only, no scripts. Use ogr2ogr.

Source: USGS Water Data OGC API, https://api.waterdata.usgs.gov/ogcapi/v1
(read with GDAL's OAPIF driver), collection monitoring-locations.
Filter: bbox: aoi (passed as -spat) and site types ST and OC with their
subtypes (site_type_code IN ('ST','OC') OR LIKE 'ST-%' OR LIKE 'OC-%').
Output: data/bronze/bronze_usgs_gauge_locations.parquet, GeoParquet,
EPSG:4326, no -t_srs. Show me the YAML before saving.
```

Then run it:

```
/01-run-a-pipeline configs/09_usgs_gauge_locations.yaml
```

**Expect:** 507 sites (ST 475, ST-TS 4, OC 1, OC-CO 27), IDs like
`USGS-01118500`.

## Prompt 6 — USGS gauge series catalog (10)

```
Use the 01-add-a-pipeline skill to create
configs/10_usgs_gauge_series_catalog.yaml. YAML only. Use ogr2ogr.

Same OGC API, collection time-series-metadata. Filter: bbox: aoi and
parameter_code IN ('00060','00065'). Output:
data/bronze/bronze_usgs_gauge_series_catalog.parquet, plain Parquet, no
geometry (-nlt NONE). Show me the YAML before saving.
```

Then run it:

```
Use the 01-run-a-pipeline skill to run configs/10_usgs_gauge_series_catalog.yaml.
Open the source with OAPIF:https://api.waterdata.usgs.gov/ogcapi/v1,
layer time-series-metadata. Use -spat from _aoi.yaml, -nlt NONE, the
config's -where, and -lco COMPRESSION=ZSTD. Show me the command first.
After it runs, report the row count and a few rows of
monitoring_location_id, parameter_code, begin, end. Then check how many
monitoring_location_id values match id in the locations file.
```

**Expect:** several series per gauge (391 rows); `begin` and `end`
arrive as timestamps.

## Prompt 6.5 — USGS gauge daily values (11)

Added after the other layers, so it's numbered 6.5 to keep the prompts
below in step with their configs.

```
Use the 01-add-a-pipeline skill to create configs/11_usgs_gauge_daily.yaml.
YAML only. Use ogr2ogr.

Source: the USGS Water Data OGC API daily values collection, for the
gauges in the AOI, parameters 00060 and 00065. Before writing the YAML,
probe it read-only: confirm the collection name, its fields, how to
filter by date range, and how many rows one year returns for the AOI.
Also check which URL GDAL's OAPIF driver actually requests for the
filters (--debug on).

Range 2015-01-01 to the present (open end), refresh_window_days: 90.
Drop geometry (-nlt NONE); join to 09 on monitoring_location_id. Keep
all three statistics. One request per year per parameter, and the run
must fail if a response has a "next" link. Add silver: keys for the
casts (value to DOUBLE, time to DATE) and the sort order. Show me the
YAML before saving.
```

Then land it and carry it through:

```
Plan first. Add a usgs_gauge_daily method to scripts/01_ingest_bronze.sh:
no bronze file -> one request per year per parameter from the config's
start to today; otherwise the last refresh_window_days, merged into
bronze on (time_series_id, time); and if the config's start is earlier
than the oldest day in bronze, backfill the missing years. USGS_API_KEY
from .env. Same safe replace, unchanged check and log line as the other
layers. Then run 01, 02 and 03 for this layer only and show me the
bronze, silver and lake row counts.
```

**Expect:** about 14–17k rows per year (14,374 in 2015 to 16,587 in
2025); 182,462 rows for 2015-01-01 to 2026-10-29 (47 sites, 48 series).
OAPIF sends neither the parameter
list nor the date range to the server properly, which is why the script
reads the items URL directly.

## Prompt 7 — USACE NSI structures (12)

```
Use the 01-add-a-pipeline skill to create
configs/12_usace_nsi_structures.yaml. YAML only. Use ogr2ogr.

Source: https://nsi.sec.usace.army.mil/nsiapi/structures (no key).
The API takes bbox as a closed polygon ring of lon,lat pairs built from
_aoi.yaml (W,S,E,S,E,N,W,N,W,S). Use that instead of a per-county loop.
Output: data/bronze/bronze_usace_nsi_structures.parquet, GeoParquet,
EPSG:4326, all fields kept.

Before writing the YAML, probe a tiny box (about 1 km across) inside
the AOI with ogrinfo -ro -so and show me the feature count and field
names. Do not
download the full AOI.
```

Then run it:

```
Use the 01-run-a-pipeline skill to run configs/12_usace_nsi_structures.yaml.
Follow the config's two-step run: curl --fail (with set -o pipefail)
downloads fmt=fs to data/_tmp/, then ogr2ogr reads it as GeoJSONSeq.
Run the download in the background and check on it. If curl fails,
stop and report; don't retry or split the AOI. If ogr2ogr fails, keep
the download. After success, report row count, file size, x/y range vs
_aoi.yaml and firmzone value counts, update the Size note, then delete
the temp file.
```

**Expect:** 500,844 structures and a 53.2 MB parquet. Run by hand, not
nightly.

## Prompt 8 — USGS WBD HUC12 watersheds (13)

```
Use the 01-add-a-pipeline skill to create configs/13_usgs_wbd_huc12.yaml.
YAML only. Use ogr2ogr with the ESRIJSON driver (f=json).

Source: https://hydro.nationalmap.gov/arcgis/rest/services/wbd/MapServer/6/query
(confirm layer 6 is HUC12). Pass the AOI as an envelope in the URL:
geometry=W,S,E,N&geometryType=esriGeometryEnvelope&inSR=4326
&spatialRel=esriSpatialRelIntersects&outSR=4326&outFields=*&where=1=1
No clipping: watersheds touching the AOI come back whole. huc12 stays
text. Output: data/bronze/bronze_usgs_wbd_huc12.parquet, EPSG:4326.

Before writing the YAML, run a read-only ogrinfo probe on the full AOI
and report feature count, geometry type, CRS, fields and paging.
```

Then run it:

```
Use the 01-run-a-pipeline skill to run configs/13_usgs_wbd_huc12.yaml.
Use scripts/01_ingest_bronze.sh usgs_wbd_huc12: it pages the query (page
size and order field from the config), retries failed pages, and fails
unless the landed rows equal the service's count. -lco COMPRESSION=ZSTD,
no -t_srs. Show me the command first. After it runs, report row count, file size, that huc12
is text, and the geometry bbox. Add a first-run line and commit.
```

**Expect:** 76 watersheds, in four pages of 25 (a single request can
time out with HTTP 504). Run by hand, not nightly.

## Prompt 9 — MRLC NLCD land cover (14)

```
Use the 01-add-a-pipeline skill to create configs/14_mrlc_land_cover.yaml.
YAML only. Use GDAL command-line tools, not Python.

Source: MRLC Annual NLCD, one CONUS ZIP per year:
https://www.mrlc.gov/downloads/sciweb1/shared/mrlc/data-bundles/Annual_NLCD_LndCov_{year}_CU_C1V2.zip
Confirm the latest year and collection. Check for a cloud COG first,
then whether the ZIP member is stored or deflated, before choosing
between remote read and download.

Window to the AOI with gdal_translate -projwin and -projwin_srs
EPSG:4326 (no clip). Output data/bronze/rasters/bronze_mrlc_land_cover_{year}.tif
as a COG with -co RESAMPLING=NEAREST and -co COMPRESS=DEFLATE. Keep the
native CRS (check it; it may not be EPSG:5070), nodata, color table and
class legend. Year as a single config value. Add a run checklist to the
notes: extent covers the AOI, class legend present (embedded or
sidecar), nodata correct, color table present.

Probe the source with gdalinfo first. Show me the YAML before saving.
```

Then run it:

```
Use the 01-run-a-pipeline skill to run configs/14_mrlc_land_cover.yaml.
Follow the three-step run and the run checklist in the config notes.
Echo the AOI values and year before gdal_translate, and quote each one
separately (zsh doesn't split variables). mkdir -p the output folder.
If any checklist item fails, keep the ZIP and stop. After success,
report file size, dimensions and per-class pixel counts (with
--config GDAL_PAM_ENABLED NO so no .aux.xml is written), add a
first-run line, delete the ZIP and commit.
```

**Expect:** 2025 is the latest year; a 2.7 MB COG (2,673,544 bytes),
3100 × 3940 pixels, 15 of the 16 legend classes present (no 12,
Perennial Ice/Snow). The coverage check runs in the raster's own CRS.

---

## Prompt 10 — Verify everything

```
For every parquet file in data/bronze/, print: file name, row count, and
whether it has a geometry column. One table. Use DuckDB. Show the
command first.
```

**Should happen:** ten files, counts matching the README table (8,347
FEMA, 630,131 buildings, 507 gauge locations, and so on), geometry on all
except wildfire, the gauge series catalog and gauge daily values.
Screenshot it.

## Prompt 11 — Cold-test rehearsal (you, not Claude)

Close Claude Code. Open a blank terminal. Pull a filtered slice of any
remote GeoParquet to disk with a logged row count, under 10 minutes, no
notes. That's the cold test; the agent ran pipelines, but you own the
skill.

### My solution (from the Harris County run, the course example)

Updated to the `2026-10-21.0` release; older releases get removed from
S3, so check `scripts/01_ingest_bronze.sh latest` if these fail.

```sql
## START duckdb from COMMAND LINE
duckdb

INSTALL spatial; LOAD spatial;
INSTALL httpfs;  LOAD httpfs;
SET s3_region = 'us-west-2';

## FIND THEMES
# SELECT DISTINCT regexp_extract(file, 'theme=[^/]+/type=[^/]+') AS theme_type
FROM glob('s3://overturemaps-us-west-2/release/2026-10-21.0/*/*/*');

## DESCRIBE COLUMNS INSIDE THEME (i.e., buildings)
# DESCRIBE SELECT * FROM read_parquet('s3://overturemaps-us-west-2/release/2026-10-21.0/theme=buildings/type=building/*');

## DISPLAY TOP 5 RECORDS IN THEME
# SELECT * FROM read_parquet('s3://overturemaps-us-west-2/release/2026-10-21.0/theme=buildings/type=building/*') LIMIT 5;

## FILTER SLICE DATA FROM GEOPARQUET
COPY (
  SELECT id, names.primary AS name, geometry
  FROM read_parquet('s3://overturemaps-us-west-2/release/2026-10-21.0/theme=buildings/type=building/*')
  WHERE bbox.xmin BETWEEN -95.40 AND -95.35
    AND bbox.ymin BETWEEN 29.74 AND 29.78
) TO 'houston_places.parquet' (FORMAT parquet);

## EXIT DUCKDB from CMD LINE
.quit

## TEST ON CMD LINE OUTSIDE OF DUCKDB
duckdb -c "SELECT count(*) AS rows FROM 'houston_places.parquet';" | tee -a cold_test.log
cat cold_test.log

```

## Prompt 12 — Commit and push

```
Commit and push the changes from this step:
- Show me git status first.
- Stage configs/, rules/, CLAUDE.md, .gitignore and .claude/skills/
  files that changed. Nothing in data/.
- Commit message: "Bronze ingest: config-driven pipelines landing"
- Push to origin main. If the push fails, stop and show me the error;
  don't retry or force.
```

---

## Without the agent

`scripts/01_ingest_bronze.sh` lands the same layers directly, using each
config and `_aoi.yaml`. Run from the repo root with `mgis` active:

```bash
scripts/01_ingest_bronze.sh list                  # every layer, its config and method
scripts/01_ingest_bronze.sh census_tracts         # land one layer
scripts/01_ingest_bronze.sh usgs_gauge_daily      # first run, then the last 90 days (+ backfill)
scripts/01_ingest_bronze.sh usgs_wbd_huc12        # by hand: paged, retried, count-checked
scripts/01_ingest_bronze.sh all                   # land every layer (large downloads)
scripts/01_ingest_bronze.sh latest                # Overture releases on S3, newest and pinned
scripts/01_ingest_bronze.sh describe places/place # Overture columns for a theme/type
```

Each run writes to `data/_tmp/` first, keeps the old bronze file if the
new one is identical, and logs to `data/bronze/ingest_bronze.log`.

`usgs_gauge_daily` downloads everything from the config's start on its
first run; after that, each run re-downloads the last 90 days and merges
them in, and backfills any years before the oldest day in bronze if the
start date has moved earlier. The USGS layers read `USGS_API_KEY` from
`.env` (see Setup).
