# Architecture decisions

Date: 2026-11-05
State: as of 2026-11-05 (what ran then, steps 01-05). Update 2026-11-10: later changes are in the dated updates below and in the step 07 and 08 READMEs.

Format: `box → stated why`, recorded verbatim.

## Sources
- Area of interest: Rhode Island, all five counties, set once in configs/_aoi.yaml.
- Eight external public sources (Overture Maps buildings, FEMA NFHL as one ZIP per AOI county, Census TIGER tracts and counties, USFS Wildfire Risk to Communities, USGS Water Data OGC API for stream, tidal and coastal gauges, USACE National Structure Inventory, USGS WBD HUC12, MRLC Annual NLCD) → "all external, all public, none produced by me". "Nothing is edited or collected by me; I only produce the derived layers (silver and the lake)."
- Run by hand, not in the nightly-ri flow: USGS WBD HUC12 (the service often returns 504s), plus the USACE NSI structures and MRLC land cover (they change rarely).
- Matt's raster examples (configs 07 and 08) → in the repo but not run.

## Workloads
- Nightly build → analytical: "Batch jobs that read and rewrite whole tables; nothing touches single records."
- Contract gate → analytical: "It scans every table each night."
- Querying the lake → analytical.
- Transactional → none: "Nobody edits records; the lake only changes by whole-table refreshes."
- Serving → "none yet. There is no web map or API."
- Update 2026-12-23 → Serving: a static web map on GitHub Pages now exists (step 10); see "Serving the map" below. There is still no API.

## Lake
- Bronze (data/bronze/) → one bronze_<layer>.parquet per source in its native CRS, plus the land cover raster. "Landed raw by scripts/01_ingest_bronze.sh."
- Silver (data/silver/) → one silver_<layer>.parquet per layer, built by scripts/02_optimize_silver.sh: EPSG:4326, geometry repaired, Hilbert sorted, with a bbox column.
- DuckLake catalog (data/catalog/groundwork.ducklake, data in data/lake/) → eight tables: lake.silver_overture_buildings, lake.silver_fema_nfhl, lake.silver_census_tracts, lake.silver_tiger_counties, lake.silver_usgs_gauge_locations, lake.silver_usgs_gauge_daily, lake.silver_usace_nsi_structures, lake.silver_usgs_wbd_huc12.
- Gold → "none yet. No pre-built answers exist; that comes in later weeks."
- Update 2026-11-10 → Gold: two derived tables now exist, lake.structures_master and lake.huc12_summary, built by transform.sh (steps 07 and 08).
- Update 2026-11-10 → DuckLake catalog: ten tables, the eight lake.silver_* tables above plus the two derived tables.

## Engines
- Nightly build, the nightly-ri flow in Prefect at 2 AM → "it was the course's second rung after cron, and it gives retries, run history and a dashboard, so a failed night is visible."
- Ingest, GDAL (ogr2ogr, gdal_translate) and curl → "ogr2ogr reads almost any source format and writes GeoParquet; curl handles the downloads that need retries."
- Optimize, DuckDB → "it writes GeoParquet with the sort, compression and bbox settings in one SQL step."
- Refresh, DuckLake → "table names, atomic swaps and snapshots for rollback, without running a database server."
- Contract gate, DuckDB via checks.sh as a Prefect task → "the checks are plain SQL against the silver files."
- Querying the lake, DuckDB (CLI and UI) with DuckLake → "it runs locally, reads GeoParquet directly, and has spatial functions."
- Overall → "Honestly, the engines came from the course; the reasons above are what I learned about why they fit."
- Update 2026-11-10 → Transforms, DuckDB SQL through transform.sh: numbered files in transform/, run in order after the lake refresh, each skipped when its inputs are unchanged. → "Analytical batch work over tables already in the lake: no server needed, and the design lives in the SQL files in git."

## Engine for the spatial joins

Date: 2026-11-10
State: current (the structures × HUC12 join in transform 10)

- Spatial joins, DuckDB → "DuckDB. SedonaDB was about 6x faster, but the join takes under 3 seconds either way, which doesn't matter for a nightly job. Keeping one engine keeps the transforms simple: plain SQL files that read lake tables by name."
- Benchmark → structures × HUC12 point-in-polygon: 500,844 points, ST_Within 76 HUC12 polygons, LEFT JOIN. Both engines read the same GeoParquet exports. Median of 3 fresh runs: DuckDB 1.5.6 2.58 s, SedonaDB 0.5.0 0.43 s. Identical results: 500,844 rows and the same huc12 for every fd_id. Run on an Apple M1 Pro (10 cores, 16 GB).
- When to revisit → "I'd revisit SedonaDB if a join gets slow, for example one against many complex flood polygons."
- Limits → "It tested one join only, points against 76 polygons. It didn't test a polygon-to-polygon join or a join against many complex polygons like the FEMA zones, where Harris showed a much bigger gap. The structures file wasn't Hilbert-sorted and the bbox prefilter wasn't used, so both times could be faster."

## Delivery
- Consumer → "Nothing consumes it yet, apart from me running ad hoc queries in the DuckDB UI." Intentions, not built: "the data foundation for future modelling and possibly a web map."
- Update 2026-12-23 → Delivery: the public web map is built (step 10); see "Serving the map" below.

## The tier (where it deliberately stops)
- "It stops at the lake: a nightly-updated, contract-checked set of tables that I'll use for a future model. That's all I need right now."
- Update 2026-11-10 → Contracts: the gate covers the eight silver tables only. lake.structures_master and lake.huc12_summary have no contract; their only check is the grain check, run by hand.
- Not built: "a database server (PostGIS), a serving layer (tiles or an API), gold tables, cloud hosting or failure alerts, because nothing needs them yet. My focus is the analysis, not data engineering."
- Update 2026-11-10 → Not built: two gold tables now exist (lake.structures_master and lake.huc12_summary). The database server, the serving layer, cloud hosting and failure alerts are still not built.
- Update 2026-12-24 → The map's areas changed from subbasins to towns (Census county subdivisions): policies and claims come by county and tract, not by watershed. Four more gold tables feed it (`unit_flood_exposure`, `unit_nfip_claims`, `unit_nfip_policies`, `unit_flood_summary`). The subbasin and gauge layers left the map; their tables and exports stay in the pipeline.
- Update 2026-12-23 → The tier: the serving layer is now built as a static web map (see "Serving the map" below). Five gold tables exist (`structures_master`, `huc12_summary`, `huc12_occupancy`, `buildings`, `aoi_outline`) and the gate covers ten silver tables. Cloud hosting is only the static map on GitHub Pages. The database server, an API and failure alerts are still not built.

## Serving the map

Date: 2026-12-23
State: current (step 10, the static web map)

- Static tiles on GitHub Pages → "No server to run or pay for: GitHub Pages hosts the files for free and the browser reads only the parts of each PMTiles file it needs. The data changes in batches, so pre-built tiles are enough, and anyone can open the map from one public link or publish their own copy the same way."
- Exports by hand → "A new tile file changes the public map, so I check the export's report and approve it before it's committed and published. A bad night, like the Overture release removal, should never reach the live map automatically, and the sources change rarely anyway."
- USA Structures for building outlines → "Overture was missing buildings in some Providence County tracts: in the worst, 72.2% of the NSI points had no Overture building within 20 m, which I found by checking the map on the ground. USA Structures, from FEMA and Oak Ridge National Laboratory, leaves 3,504 of 360,549 NSI points (1.0%) with no building within 20 m, so it covers 99% of them, and it is made for hazard work."
- Where it is written down → the web layers, the decisions and the numbers are in [`10_web_map/README.md`](../10_web_map/README.md).

## Named risks (accepted)

Date: 2026-11-05

1. Silent staleness → "There are no alerts by choice; the morning check is the alert, so if I skip it the lake can go stale for days without anyone knowing."
2. Unlisted columns → "A column the contract doesn't list is not checked. The change passes the gate, the refresh puts it into the lake, and nothing fails until a query that uses the old name breaks. [...] That's the trade of a short required_columns list: I only guard the columns I depend on."
3. Large releases at 10x → "The disk goes first." "A night with a big change, such as a new Overture release at 10x, could run for hours."
4. Overlapping runs → "My protection is a habit: no manual rebuilds near 2 AM, and close the UI before going to bed. As the only user, I accept that."
5. Provenance after 30 days → "After 30 days I can't reproduce the inputs: the snapshots have expired, and FEMA replaces old files at the source, so the old vintage can't be downloaded again. [...] That's a real gap for a model. When the model exists, its inputs need to be saved with it, not left to the 30-day window. For now I accept the risk."
