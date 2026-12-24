# natural_hazard_pipeline

A spatial data pipeline for natural hazard analysis in a user-defined area
of interest: one state or a list of counties within one state, set in
`configs/_aoi.yaml`.
The first area is Rhode Island. It downloads public data every night, turns
it into analysis-ready GeoParquet, catalogs it in a versioned data lake, and
refuses to update the lake when the data breaks its promises.

The pipeline is built two ways side by side:

- **Agentic:** Claude Code in VS Code, guided by rules, skills and
  prompts that live in this repo.
- **Scripted:** plain shell scripts that do the same steps without an
  agent.

Use whichever suits you. Both read the same configs and write the same
files.

**The live map:** <https://pamelaagreen.github.io/natural_hazard_pipeline/>
(a static web map of Rhode Island flood exposure and flood insurance by town, built in step 10).

Built while working through [Matt Forrest's SpatialLab (Modern GIS)](https://forrest.nyc/go/spatial-lab/).
Matt's original kit is not in this repo; the versions here are adapted to this project.

## Status

**Foundations: complete.** The data is landed, stored, named, scheduled
and trusted (steps 01 to 05 below). Steps 06 to 08 add the architecture,
the transforms and the spatial joins. Step 10 adds the web map.

**The gold tables:** `structures_master`, `huc12_summary` and
`huc12_occupancy` (steps 07 and 08), then `buildings` and `aoi_outline`
(step 10), and the town tables `unit_flood_exposure`, `unit_nfip_claims`,
`unit_nfip_policies` and `unit_flood_summary` (transforms 59 to 64), all built by
the nightly transforms. The map reads `unit_flood_summary`.

The results are screening-level estimates from public data, not a risk
assessment; see "Limits of the data" in
[`08_spatial_joins/README.md`](08_spatial_joins/README.md#limits-of-the-data).

**Next:** more gold layers built on this foundation: analysis and
classification.

## How the data flows

```
public sources ──▶ bronze ──▶ silver ──▶ gate ──▶ lake
                  (raw,       (EPSG:4326,  (contract  (DuckLake catalog:
                  native CRS)  optimized    checks)    names, snapshots,
                               GeoParquet)             time travel)
```

| Layer | Where | What it is |
|---|---|---|
| **Bronze** | `data/bronze/` | the source data as landed, raw: native CRS, fields as delivered, saved as (Geo)Parquet (rasters as GeoTIFF) |
| **Silver** | `data/silver/` | one Parquet file per layer: GeoParquet in EPSG:4326 with a `bbox` column, Hilbert-sorted over the area of interest, ZSTD (valid MULTIPOLYGONs, or POINTs for gauges and structures); the daily gauge values are a plain table |
| **Lake** | `data/catalog/` and `data/lake/` | a DuckLake catalog over the silver tables, with every change kept as a snapshot, plus the five gold tables built by `transform/` (`structures_master`, `huc12_summary`, `huc12_occupancy`, `buildings`, `aoi_outline`) |

`data/` is not in git; the pipeline rebuilds it.

## The steps

Each step has its own folder with a `README.md` (what it does, the
decisions behind it, results and lessons) and a runbook (the agent
prompts, in order). Start there for the details.

| Step | What it does | Folder | Script | Agent skills |
|---|---|---|---|---|
| **01 Ingest bronze** | Downloads every source into bronze, safely: an unchanged file is kept, a failed download never replaces a good file | [`01_ingest_bronze/`](01_ingest_bronze/) | `scripts/01_ingest_bronze.sh` | `.claude/skills/01-*` |
| **02 Optimize silver** | Reprojects, repairs geometry and writes optimized GeoParquet | [`02_optimize_silver/`](02_optimize_silver/) | `scripts/02_optimize_silver.sh` | `02-write-optimal-geoparquet` |
| **03 Build the data lake** | Registers silver in DuckLake: table names, snapshots, rollback | [`03_build_datalake/`](03_build_datalake/) | `scripts/03_build_datalake.sh` | `03-set-up-ducklake`, `03-refresh-a-table`, `03-time-travel` |
| **04 Orchestration** | Runs the whole pipeline every night at 2 AM and makes failures visible | [`04_pipeline_orchestration/`](04_pipeline_orchestration/) | `scripts/04_pipeline_orchestration.sh` | `04-schedule-with-cron`, `04-stand-up-prefect`, `04-schedule-with-prefect`, `04-check-last-night` |
| **05 Contracts and the gate** | Tests each silver table against its contract before the lake is refreshed | [`05_data_contracts_gates/`](05_data_contracts_gates/) | `checks.sh` | `05-write-a-contract`, `05-run-the-gate`, `05-wire-the-gate` |
| **06 Architecture** | Draws the system as it runs today and defends every box: a diagram, a decision log and named risks. No code | [`06_architecture/`](06_architecture/) | none | `06-draw-the-architecture`, `06-defend-the-architecture` |
| **07 Idempotency and transforms** | Proves the nightly run is safe to rerun, then builds derived lake tables from numbered SQL files, each with a grain check | [`07_idempotency_determinism/`](07_idempotency_determinism/) | `transform.sh` | `07-make-it-idempotent`, `07-add-a-transform`, `07-dev-sandbox` |
| **08 Spatial joins** | Joins the structures to HUC12 watersheds and FEMA flood bands (SFHA, 0.2%, outside), summarizes each watershed with its gauges, and benchmarks the join in DuckDB and SedonaDB | [`08_spatial_joins/`](08_spatial_joins/) | `transform.sh` | `08-the-big-join`, `08-benchmark-an-engine`, `07-add-a-transform`, `07-dev-sandbox` |
| **10 Web map** | Exports the gold tables as PMTiles and JSON and publishes a static MapLibre map with GitHub Pages: towns colored by flood exposure, flood insurance policies and claims, flood zones, one polygon per building, an outline of the area, and four basemaps | [`10_web_map/`](10_web_map/) | `scripts/10_export_web.sh` | `10-export-web-layers`, `07-add-a-transform`, `07-dev-sandbox` |

**Architecture:** how the pieces fit together is in [`docs/architecture.mmd`](docs/architecture.mmd) (Mermaid diagram), with the reasons and named risks in [`docs/architecture-decisions.md`](docs/architecture-decisions.md).

## Repo layout

```
natural_hazard_pipeline/
├── README.md                  ← this file
├── CLAUDE.md                  ← rules Claude Code loads in every session
├── rules/                     ← the rules CLAUDE.md imports
├── .claude/skills/            ← agent skills, one folder per skill
├── cards/                     ← reference cards (for example, GeoParquet settings)
├── configs/                   ← one YAML per data source, plus _aoi.yaml and _lake.yaml
├── contracts/                 ← one YAML contract per silver table
├── transform/                 ← numbered SQL files that build derived lake tables
├── scripts/                   ← the numbered step scripts and lake helpers
├── 01_ingest_bronze/          ← step docs: README and runbook
├── 02_optimize_silver/
├── 03_build_datalake/
├── 04_pipeline_orchestration/
├── 05_data_contracts_gates/
├── 06_architecture/
├── 07_idempotency_determinism/
├── 08_spatial_joins/
├── 10_web_map/                ← step docs: README and runbook
├── web/                       ← the static map: index.html, css/, js/, and data/ (PMTiles and JSON)
├── docs/                      ← the architecture diagram and the decision log
├── .github/workflows/         ← pages.yml, publishes web/ with GitHub Pages
├── ingest.sh                  ← nightly step: download
├── optimize.sh                ← nightly step: build silver
├── checks.sh                  ← nightly step: the contract gate
├── refresh_lake.sh            ← nightly step: refresh the lake, expire old snapshots
├── transform.sh               ← nightly step: run the transforms, skipping any whose inputs are unchanged
├── nightly_flow.py            ← the Prefect flow that runs the five steps (live scheduler)
├── run_nightly.sh             ← the cron version of the same run (fallback)
├── environment.yml            ← the mgis environment
└── .env.example               ← the API keys the pipeline needs, without values
```

Not in git: `data/`, `logs/`, `cold_test/`, `.env`.

## Setup (once)

**1. The environment.** From the repo root:

```bash
mamba env create -f environment.yml
mamba activate mgis
```

This installs Python, DuckDB (library and command line), GDAL and the
Python packages, all from conda-forge, plus Prefect from pip.

**2. The API key.** Copy `.env.example` to `.env` and fill in
`USGS_API_KEY` (a free key from api.waterdata.usgs.gov). `.env` stays
out of git.

**3. The DuckDB UI** (optional, for browsing the lake):

```bash
duckdb -c "INSTALL ui;"
```

**4. The first build,** from the repo root:

```bash
./ingest.sh
./optimize.sh
scripts/03_build_datalake.sh setup
./checks.sh
```

NSI structures, land cover and the HUC12 watersheds change rarely or not
at all (and the WBD service often returns 504s), so they're not in the
nightly run; download and build them by hand (see step 01).

## Two ways to work

### With the agent (Claude Code in VS Code)

Open the repo in VS Code and start Claude Code. `CLAUDE.md` loads the
project rules (run commands in the `mgis` environment, take the bounding
box from `configs/_aoi.yaml`, measure areas and distances in
`measure_crs`, land data raw, show a plan before acting and every command
before running it, no course weeks in commit messages). Skills are called
by name, for example:

```
/05-run-the-gate
```

Each step's runbook lists the prompts in order, with what should happen
after each one. Paste one at a time, and don't move on until the current
one lands.

### With the scripts

Every step also works without the agent. Run from the repo root with
`mgis` active:

```bash
scripts/01_ingest_bronze.sh list                       # the layers it knows
scripts/01_ingest_bronze.sh <layer>                    # download one layer
scripts/02_optimize_silver.sh --force <layer>          # rebuild one silver layer
scripts/03_build_datalake.sh refresh <table>           # refresh one lake table
scripts/03_build_datalake.sh history                   # the snapshot history
scripts/03_build_datalake.sh rollback <table> <snapshot>
scripts/lake.sh                                        # a DuckDB session with the lake attached
scripts/lake_ui.sh                                     # the same, in the DuckDB UI
./checks.sh                                            # run the contract gate
scripts/04_pipeline_orchestration.sh check             # the morning check
```

The four numbered scripts print their usage when run with no arguments.

## The nightly run

Prefect runs the pipeline at 2 AM New York time:

```
ingest ──▶ optimize ──▶ contract gate ──▶ refresh lake ──▶ transform
```

Each step skips work when nothing has changed, so a quiet night takes a
few minutes and adds no snapshots. If the gate finds a broken promise,
the run stops before the lake is touched, and the lake keeps the last
good data.

Two terminals stay open, with the Mac plugged in:

```bash
# Terminal 1: the Prefect server (dashboard at http://localhost:4200)
mamba activate mgis
prefect server start

# Terminal 2: the flow, waiting for 2 AM
mamba activate mgis
cd ~/Desktop/Career/Python/natural_hazard_pipeline
python3 nightly_flow.py
```

After editing `nightly_flow.py`, restart terminal 2. Changes to the step
scripts, configs or contracts take effect on the next run.

**Each morning:** `/04-check-last-night` with the agent, or
`scripts/04_pipeline_orchestration.sh check` without it.

## The data

The area of interest is a box computed from the TIGER boundaries of the
counties listed in `configs/_aoi.yaml` (currently Rhode Island, state 44),
set there with the CRS settings (`silver_crs: EPSG:4326` for storage,
`measure_crs: EPSG:5070` for areas and distances).

| Config | Source | In the lake |
|---|---|---|
| `01` | Overture Maps buildings | `silver_overture_buildings` |
| `03` | FEMA flood hazard zones (NFHL) | `silver_fema_nfhl` |
| `04` | Census tracts, 2020 | `silver_census_tracts` |
| `05` | USFS wildfire risk, county scores (Excel, the AOI counties) | no, a table with no silver layer; joins to config 06 |
| `06` | TIGER counties (the AOI counties) | `silver_tiger_counties` |
| `07`, `08` | Landsat Heat Index & NOAA NCEI nClimGrid products | not run |
| `09` | USGS stream gauge locations | `silver_usgs_gauge_locations` |
| `10` | USGS gauge series catalog | no, a lookup for config 11 |
| `11` | USGS daily gauge values, 2015 to now | `silver_usgs_gauge_daily` |
| `12` | USACE National Structure Inventory | `silver_usace_nsi_structures` |
| `13` | USGS watersheds (WBD HUC12) | `silver_usgs_wbd_huc12` |
| `14` | MRLC land cover (raster) | not run |
| `16` | USA Structures building outlines (FEMA and Oak Ridge National Laboratory), by hand | `silver_usa_structures` |
| `17` | Census cartographic boundary counties (clipped to the shoreline), by hand | `silver_census_cb_counties` |

## Choosing an AOI

The area of interest is set in `configs/_aoi.yaml`. It is either one state
or a list of counties within one state, never several states. Rhode Island
(state 44, five counties) is the worked example, and it is the only AOI the
pipeline has been run on. The AOI counties are not typed into the transforms:
they come from the lake tables that `configs/_aoi.yaml` fills.

Changing to another state or to a smaller AOI is not yet a one-line edit.
What does not work yet:

- **State-wide downloads.** Config 16 (USA Structures) filters by state, and
  configs 19 and 20 (NFIP claims and policies) filter by state. For Harris
  County, Texas, they would still download all of Texas. Policies have no
  county field, so a county filter would need the `censusGeoid` prefix, which
  is untested. Paging and the yearly completeness counts could time out on a
  large state.
- **Contract row floors.** The floors in `contracts/` are set for Rhode Island.
  The exact counts (counties 5, county subdivisions 39, tracts 250, HUC12s 76)
  and the percentage floors (Overture, NSI, structures, flood hazard layer,
  gauges, NFIP) all fail the gate for a different AOI until they are reset.
- **EPSG:5070 is for the lower 48 only.** `measure_crs` and the `EPSG:5070`
  typed in transforms 10, 40, 60 and 61 are CONUS Albers. They would give
  wrong areas and distances for Alaska, Hawaii or Puerto Rico.
- **Full land-cover download.** Config 14 downloads the whole CONUS bundle
  (about 1.5 GB) whatever the AOI, then clips it.
- **Rhode Island wording in the map.** The subtitle (`page.subtitle`) and the
  imagery percentage in the About text in `web/js/config.js`, and the subtitle
  in `web/index.html`, say Rhode Island, and so does the documentation of the
  web layers. The unit noun (`unit`: town) and the "county subdivision" text
  also fit New England better than other states, where Census county
  subdivisions can be townships, districts or precincts. The map's starting
  view follows the tile bounds, so it does not need changing.

This list comes from reading the configs, contracts, transforms and web code.
It has not been tested with a second AOI.

## Publishing your own copy

The map is the folder `web/`, so any host that serves files and honors HTTP
Range requests works. To publish a copy on GitHub Pages: fork or push the
repo, then in the repository go to Settings, Pages, and set Source to
"GitHub Actions". `.github/workflows/pages.yml` publishes `web/` whenever
`main` changes anything under it, and you can run it by hand from the Actions
tab. To try the map locally, run `python3 scripts/serve_web.py 8765` and open
<http://localhost:8765/>; Python's built-in `http.server` does not serve Range
requests, so the map will not start with it. To rebuild the tiles for your own
area, change `configs/_aoi.yaml`, rebuild the lake, and run
`scripts/10_export_web.sh all`; the details are in
[`10_web_map/`](10_web_map/).

## How this was built

This project was built with Claude Code. Working from the prompts, rules and
skills in this repo, the agent wrote most of the shell scripts, configs and
docs; I directed the work and reviewed and approved each change.

## Credits

The data comes from the public sources listed above.

Original skills in `.claude/skills/` were modified from Matt Forrest's
[SpatialLab pipelines roadmap](https://forrest.nyc/go/spatial-lab/) with additional skills and modifications made for this analysis.
