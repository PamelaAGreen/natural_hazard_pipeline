# 03 — Build the Data Lake

Put a catalog over the silver layer, so every table has a name, every
change is a recorded commit, and any mistake can be undone. Builds on
the DuckLake kit from [Matt Forrest's SpatialLab (Modern GIS)](https://forrest.nyc/go/spatial-lab/),
adapted to my eight silver tables.

*Update 2026-12-23: the lake now holds ten silver tables (`silver_usa_structures`
and `silver_census_cb_counties` were added by hand in step 10) and five gold
tables. The counts and snapshots below are from the first build; see
[`10_web_map/`](../10_web_map/).*

## What a data lake and a catalog are

- **Data lake:** data stored as open files (here, Parquet) and queried
  directly, without a database server.
- **Table:** a named dataset with a fixed set of columns. Each silver
  file is effectively a table, but on its own it has no name, no
  version history, and no protection from a half-written update.
- **Catalog (DuckLake):** a small database that tracks the tables: their
  names, which Parquet files hold their data, their schemas, and every
  change as a **snapshot**. That gives you names
  (`lake.silver_census_tracts` instead of a file path), **atomic commits**
  (a change completes fully or not at all), and **time travel** (query
  or restore any earlier snapshot).

Rasters (the NLCD land cover COG) stay as files. Catalogs manage tables,
and rasters are grids, not tables.

## Layout

```
data/catalog/groundwork.ducklake   ← the catalog: names, schemas, snapshots
data/catalog/refresh_checksums.tsv ← checksum of each silver file at its last refresh
data/lake/                         ← Parquet files DuckLake manages
data/silver/                       ← unchanged; the pipeline's build output
```

DuckLake **copies** the silver data into `data/lake/`, so the lake is a
second, managed copy: 249.4 MB of current tables (the silver files are
189.0 MB; DuckLake writes its own copies), and 420 MB in `data/lake/` on
2026-10-29, which includes the files older snapshots still use until
`expire` removes them. Everything downstream reads
the lake by name; the silver files remain what the pipeline produces.
Both `data/catalog/` and `data/lake/` are covered by `.gitignore`.

## What's in here

```
03_build_datalake/
├── README.md                        ← this overview, decisions, results
└── 03_build_datalake_runbook.md     ← the prompts, in order
```

Used by this step (elsewhere in the repo):

- `.claude/skills/03-set-up-ducklake/`, `03-refresh-a-table/`,
  `03-time-travel/`: the agent skills
- `scripts/03_build_datalake.sh`: the same steps without the agent (setup,
  refresh, history, rollback), plus snapshot expiry (`expire`)
- `configs/_lake.yaml`: `snapshot_retention_days`, read by `expire`
- `scripts/lake_ui.sh`: opens the DuckDB UI with the lake attached
- `scripts/lake.sh`: opens a terminal DuckDB session with the lake attached
- `configs/_aoi.yaml`: `silver_crs` and `measure_crs`, read by both lake
  scripts
- `refresh_lake.sh` (repo root): the nightly step script, which calls
  `03_build_datalake.sh refresh` for each nightly table

## Running without the agent

`scripts/03_build_datalake.sh refresh <table>` adds two protections the
skill leaves to your judgment:

- **A guard before the swap.** If the silver file has fewer than half the
  rows the lake table has now, the refresh is refused and nothing is
  committed. The 10-row load from the drill would be stopped here, so
  there'd be nothing to roll back.
- **Skip when unchanged.** Each refresh records a checksum of the silver
  file in `data/catalog/refresh_checksums.tsv`. If the file hasn't changed
  since, the refresh is skipped and no snapshot is added. A rollback
  clears that table's record, so the next refresh runs for real.

On the first nightly run there are no records yet, so each nightly table
is refreshed once; after that, only changed tables are. In the nightly
test run (Oct 29) five tables were refreshed once (snapshots 11–15) and
two, already refreshed by hand (gauge locations and HUC12), were skipped
as unchanged. NSI is left out of the nightly run, because its bronze is
only re-landed by hand; HUC12 is also landed by hand but stays in the
nightly optimize and refresh, which skip it when nothing has changed.

`refresh` also creates a table on its first load if it isn't in the lake
yet.

**Snapshot expiry.** After the nightly refreshes, `refresh_lake.sh` runs
`scripts/03_build_datalake.sh expire`. It expires snapshots older than
`snapshot_retention_days` in `configs/_lake.yaml` (30), then deletes the
data files no remaining snapshot uses. The current tables are never
affected, but **time travel and rollback only reach back 30 days**. Use
`expire --dry-run` to see what would go.
Expiry is also what keeps the lake from growing: `silver_usgs_gauge_daily`
is rewritten in full whenever its silver file changes, and each snapshot
keeps its own copy (7.3 MB in the lake today) until it expires. On
2026-10-29, `expire --dry-run` removed nothing: all 16 snapshots are from
that day.

## Tables

Eight tables, registered under their silver file names by one `setup`:
the seven vector layers (`silver_overture_buildings`, `silver_fema_nfhl`,
`silver_census_tracts`, `silver_tiger_counties`,
`silver_usgs_gauge_locations`, `silver_usace_nsi_structures`,
`silver_usgs_wbd_huc12`) and one table without geometry,
`silver_usgs_gauge_daily` (daily gauge values, 2015 to today).

| Table | Rows | Size in the lake |
|---|---:|---:|
| silver_overture_buildings | 630,131 | 100.7 MB |
| silver_fema_nfhl | 8,346 | 79.8 MB |
| silver_usace_nsi_structures | 500,844 | 57.9 MB |
| silver_usgs_gauge_daily | 182,462 | 7.3 MB |
| silver_usgs_wbd_huc12 | 76 | 2.3 MB |
| silver_census_tracts | 250 | 1.2 MB |
| silver_usgs_gauge_locations | 507 | 0.1 MB |
| silver_tiger_counties | 5 | 0.1 MB |

The two derived tables, `structures_master` and `huc12_summary`, come from
`transform/` (steps 07 and 08) and are not registered by `setup`.

## Decisions

**CRS settings live in `configs/_aoi.yaml`.** `silver_crs` is the CRS
every silver file and lake table is stored in (EPSG:4326), and
`measure_crs` is the CRS for area and distance calculations (EPSG:5070,
equal-area, valid across the continental US). The card, the skills,
`CLAUDE.md` and the scripts all point to these two keys, so changing a
CRS is a one-line edit. Areas are always computed by transforming inside
the query, never by storing transformed geometry.

**Lake tables don't carry the geometry's CRS.** The silver files are
tagged `OGC:CRS84`, but the tag is lost when the data is copied into the
lake. So `ST_Transform` on a lake table needs the source CRS given
explicitly (`silver_crs`), or it fails with *"Source geometry must have a
coordinate reference system"*. Any other tool reading the lake will hit
the same thing.

## Results

Prompt 2, queried by table name only:

| Question | Answer |
|---|---:|
| Buildings (`lake.silver_overture_buildings`) | 630,131 |
| Structures (`lake.silver_usace_nsi_structures`) | 500,844 |
| Zone X area (minimal flood hazard) | 2,451.97 km² |
| Zone AE area (1% annual chance) | 168.60 km² |

The lake's history for this build:

| Snapshot | What happened |
|---:|---|
| 0 | Catalog created |
| 1–8 | The eight silver tables registered by `setup` |
| 9 | HUC12 refreshed after its bronze was re-landed with the paged query (same 76 watersheds) |
| 10 | Gauge locations refreshed after the filter was widened to tidal and coastal sites: 475 → 507 rows |
| 11–15 | First nightly test run: buildings, FEMA, tracts, counties and gauge daily refreshed once to start the checksum records; row counts unchanged |

**The break-and-recover drill** (from the Harris County run, the course
example; not re-run for Rhode Island): refreshing the census tracts from a
broken 10-row file (1,115 → 10 rows, snapshot 10) and rolling back to
snapshot 9 (snapshot 11) left the mistake on record and the table whole.
The rollback didn't rewrite history: the mistake snapshot is still on
record and can still be queried.

## Lessons

- **A catalog protects how data is written, not whether it's right.**
  (From the Harris County run, the course example.) The 10-row load was a
  perfectly valid commit. Catching it took the row-count
  check in the refresh report, and fixing it took time travel. The script
  now checks the row count before committing, so a load like that is
  refused rather than undone.
- **Every refresh writes a full new copy.** `CREATE OR REPLACE` writes the
  whole table into `data/lake/` again, and older snapshots keep the old
  files. Refreshing every table nightly would add up to the size of the
  whole lake (249.4 MB of current tables here) a night even with no new
  data, which is why unchanged tables are skipped.
- **Rebuilding the same bronze gives the same silver file,** byte for byte.
  A refresh then changes nothing, so the refresh skill stops unless told
  it's a drill.
- **One writer at a time.** While the DuckDB UI has the lake open, any
  other write fails with *"Could not set lock on file"*. Close the UI
  before refreshing or rolling back.
- **The UI uses its own connection.** `SET VARIABLE` values from the
  launch command never reach it; `lake_ui.sh` defines macros
  (`silver_crs()`, `measure_crs()`) instead, which every connection sees.
- **The UI extension needs a one-time install** (`INSTALL ui;`), and this
  DuckDB build doesn't auto-load it: launch with `LOAD ui; ...;
  CALL start_ui();` rather than the `-ui` flag.
- **After a rollback, rebuild the silver file.** The rollback fixes the lake
  table only; the broken file on disk stays until it's rebuilt from bronze.
