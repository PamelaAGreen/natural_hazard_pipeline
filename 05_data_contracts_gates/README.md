# 05 — Data Contracts and the Gate

Promise what each silver table looks like, test those promises every
night, and refuse to refresh the lake when one is broken. Builds on the
contracts kit from
[Matt Forrest's SpatialLab (Modern GIS)](https://forrest.nyc/go/spatial-lab/).

## The idea

A contract is a short YAML file per table. Every line is a promise:
how many rows, how old the file can be, which columns must exist, and
the four geospatial clauses generic data-quality tools forget:

| Clause | Promise | Why it matters |
|---|---|---|
| **CRS** | `EPSG:4326`, the silver standard in `configs/_aoi.yaml` | wrong-CRS data gives wrong answers, not errors |
| **Validity** | every geometry is valid | invalid polygons break areas and overlays quietly |
| **Nulls** | no null geometries | a null drops out of every spatial join |
| **Extent** | every feature sits inside the AOI box, with a stated slack | also the CRS check: feet or metres land millions of units away |

`checks.sh` reads every contract and runs six checks per table: schema,
validity, null geometry, extent, volume and freshness. It exits 1 on
any failure.

**Where the gate sits:** between optimize and refresh. Silver may be
bad, but the lake only ever receives data that kept its promises.

## What's in here

```
05_data_contracts_gates/
├── README.md                              ← this overview, decisions, results
└── 05_data_contracts_gates_runbook.md     ← the prompts, in order
```

Used by this step (elsewhere in the repo):

- `contracts/`: one YAML contract per silver table (eight).
  *Update 2026-12-23: ten contracts now; `silver_usa_structures` and
  `silver_census_cb_counties` were added in step 10, and the Overture row
  floor below is from the first build (see [`10_web_map/`](../10_web_map/)).*
- `checks.sh` (repo root): the gate. Read-only, except for quarantine
  copies in `data/quarantine/`.
- `run_nightly.sh` and `nightly_flow.py` (repo root): both run
  `./checks.sh` between optimize and refresh.
- `.claude/skills/05-write-a-contract/`, `05-run-the-gate/`,
  `05-wire-the-gate/`: the agent skills. `05-run-the-gate` was changed
  to skip the geometry checks for tables with no geometry.

## The eight contracts

| Table | Row floor | Max age | Extent slack | Notes |
|---|---|---|---|---|
| `silver_overture_buildings` | 598,000 | 70 days | 0.05° | about 95% of 630,131; release is pinned by hand; Overture deletes releases after about 65 days |
| `silver_fema_nfhl` | 7,511 | 400 days | 0.05° | about 90% of 8,346; the portal URLs fetch the newest county releases; the max age is a starting guess |
| `silver_census_tracts` | 250 (exact) | 10 years | 0.05° | frozen 2020 vintage |
| `silver_tiger_counties` | 5 (exact) | 10 years | 0.05° | one row per `county_fips` entry in `_aoi.yaml`; the AOI box came from these counties |
| `silver_usgs_gauge_locations` | 456 | 400 days | 0.05° | about 90% of 507; a starting guess; includes tidal and coastal sites |
| `silver_usgs_gauge_daily` | 182,462 (exact) | 26 hours | none | no geometry; rebuilt every night |
| `silver_usgs_wbd_huc12` | 76 (exact) | 10 years | 2.0° | WBD is no longer updated; whole watersheds overhang the AOI by up to 1.881° |
| `silver_usace_nsi_structures` | 450,700 | 730 days | 0.05° | about 90% of 500,844; refreshed by hand; a modeled inventory, so a starting guess |

Every contract uses `on_violation: quarantine` and a short
`required_columns` list: the geometry, the `bbox` and the columns
downstream work joins on (for example `GEOID` for tracts and counties,
`FLD_AR_ID` and `FLD_ZONE` for flood zones).

## Decisions

**Floors are as tight as each source allows.** Matt's 80% is a starting
guess for a table you don't know yet. Some tables are known: Overture's
count in the AOI didn't change across its last three releases (630,131 in
each of `2026-09-23.0`, `2026-09-23.1` and `2026-10-21.0`), so its floor is
95%; the frozen tables (tracts, counties, HUC12) can't change at all, so
their floors are exact. FEMA, NSI and the gauge locations are less known:
about 90%, marked as starting guesses. A floor that trips on good data
costs little: the lake keeps last night's data, and the floor is a
one-line edit.

**Freshness measures the silver file's age, not the source's release
date.** Silver is only rebuilt when bronze changes, so for most tables
the check really asks "has the source published anything lately?"

**A freshness failure stops the whole nightly run,** including gauge
daily, which gets new data every night. So limits are long wherever a
failure would only be a reminder: 70 days for Overture (not 45), 400 days
for FEMA and the gauge locations, 730 days for NSI, and 10 years for
frozen data, where the clause exists only because the gate requires one. Gauge daily is the one table with a tight
limit: 26 hours allows one skipped rebuild, and two skipped nights in a
row turn the gate red.

**Extent slack is set per table.** Clipped layers use 0.05°, and so do the
counties: the AOI box was computed from them, so their overhang is
0.000°. Only the HUC12s are kept whole, so they overhang the AOI by design
(up to 1.881° west, 0.293° south, 0.164° east, 0.204° north); their slack,
2.0°, is a round number just above the largest overhang. Still far too
tight for wrong-CRS coordinates.

**Gauge daily gets a contract without geometry.** `checks.sh` skips
validity, null geometry, extent and the quarantine copy for any contract
with no top-level `geometry:` section, and reports them as `SKIP`.
Schema, volume and freshness still run. The busiest table stays guarded.

**Quarantine, not halt.** Both stop the run. Quarantine also saves the
offending rows to `data/quarantine/<table>_<YYYYMMDD>.parquet`, so the
morning question "which rows?" is already answered. Table-level failures
(volume, freshness) have no rows to save and behave like halt.

**The gate has no retries.** In `nightly_flow.py` it's
`run.with_options(retries=0)("contract gate", "./checks.sh")`; the other
steps keep 2 retries. Retrying a broken promise only fails more slowly.

**A failed gate leaves the bad silver file in place.** Optimize skips
silver that's newer than bronze, so the gate keeps failing every night
until someone looks. The fix is a rebuild with
`scripts/02_optimize_silver.sh --force <layer>`.

## Running it

The gate runs inside the nightly flow; nothing extra stays open. After
any change to `nightly_flow.py`, restart the serve process in terminal 2
(Ctrl+C, then `python3 nightly_flow.py`). The Prefect server in
terminal 1 doesn't need a restart. Changes to `checks.sh` or a contract
take effect on the next run with no restart.

By hand, from the repo root with `mgis` active:

```bash
./checks.sh
echo $?
```

Each morning, `/04-check-last-night` shows a gate failure as FAILED at
the `contract gate` step, with the rule named in the run log.

## Results

**Rhode Island build, 2026-10-29**

| Run | How | Result |
|---|---|---|
| Gate by hand | `./checks.sh` | green: 8 contracts, 62 PASS, 3 SKIP (gauge daily's geometry checks), 0 FAIL, exit 0; nothing quarantined |
| Nightly test run | Prefect `--once` | green; `contract gate` took about 4 s, between optimize and refresh lake |

**From the Harris County run (the course example):**

| Run | How | Result |
|---|---|---|
| Day one | `./checks.sh` by hand | green: 9 contracts, 70 PASS, 3 SKIP (gauge daily's geometry checks), exit 0 |
| Volume drill | 10-row tracts file, `./checks.sh` | `silver_census_tracts \| volume \| >=1115 \| 10 \| FAIL`, exit 1, nothing quarantined |
| Extent drill | one tract moved 50° east, `./checks.sh` | extent FAIL, exit 1; quarantine file with exactly 1 row (GEOID `48201100001`) |
| Clean nightly | Prefect deployment | green; `contract gate` between optimize and refresh |
| Poisoned nightly | Prefect, 10-row tracts file | red at `contract gate` on one attempt; `refresh lake` never ran; lake still 1,115 rows at snapshot 24 |
| Restored nightly | Prefect | green; a USGS 504 during ingest was rescued by its retry |

Each restore (`scripts/02_optimize_silver.sh --force census_tracts`)
was byte-identical to the original, so the lake saw no change.

## Lessons

- **Answer the interview from what you know about the source,** not the
  template's percentages. The agent's options were good, but it can't
  know how often FEMA or NSI really publishes.
- **Measure the overhang before choosing the slack.** The HUC12
  watersheds overhang the AOI by up to 1.881°, so they need 2.0°; the
  counties overhang by 0.000°, because the box came from them, so 0.05° is
  plenty.
- **Ask how each table gets rebuilt** before choosing its freshness
  limit. A table that's only rebuilt by hand, or never, will fail any
  short limit on healthy data.
- **Ask the agent to show a file's line** rather than trusting its memory
  of an answer. (From the Harris County run.) The counties contract was reported as 5 years when
  10 years was chosen; showing the line caught it.
- **The CRS promise is enforced by the extent check.** `checks.sh` never
  reads `geometry.crs`; a wrong CRS fails extent instead.
- **Test the failure path on purpose.** Matt's drill only breaks the row
  count, which never writes a quarantine file. A second, row-level break
  tested the quarantine copy.

## Not done here

- **Floors don't rise on their own.** Gauge daily grows every night, so
  its floor loosens over time; raise it when revisiting the other
  starting guesses.
- **Quarantine files are named by date,** so a second failure on the same
  day overwrites the first.
- **Overture's release is pinned by hand.** Ingest could pick the newest
  release itself (the ingest script's `latest` command finds it).
- **2030 census tracts** will go in a new table with its own contract,
  next to the 2020 table, when they're released.
