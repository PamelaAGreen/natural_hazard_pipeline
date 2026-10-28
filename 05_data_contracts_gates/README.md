# 05 — Data Contracts and the Gate

Promise what each silver table looks like, test those promises every
night, and refuse to refresh the lake when one is broken. Builds on the
contracts kit from Matt Forrest's SpatialLab; Matt's original kit is
kept unedited for reference in `reference/matt_kit/`.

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

- `contracts/`: one YAML contract per silver table (nine).
- `checks.sh` (repo root): the gate. Read-only, except for quarantine
  copies in `data/quarantine/`.
- `run_nightly.sh` and `nightly_flow.py` (repo root): both run
  `./checks.sh` between optimize and refresh.
- `.claude/skills/05-write-a-contract/`, `05-run-the-gate/`,
  `05-wire-the-gate/`: the agent skills. `05-run-the-gate` was changed
  to skip the geometry checks for tables with no geometry.

## The nine contracts

| Table | Row floor | Max age | Extent slack | Notes |
|---|---|---|---|---|
| `silver_hcad_parcels` | 1,500,000 | 400 days | 0.05° | count barely moves between releases |
| `silver_overture_buildings` | 1,890,000 | 70 days | 0.05° | release is pinned by hand; Overture deletes releases after about 65 days |
| `silver_fema_nfhl` | 9,725 | 180 days | 0.05° | the URL fetches the newest county release automatically |
| `silver_census_tracts` | 1,115 (exact) | 10 years | 0.05° | frozen 2020 vintage |
| `silver_tiger_counties` | 8 (exact) | 10 years | 1.0° | fixed list of 8 GEOIDs; counties reach past the AOI |
| `silver_usgs_gauge_locations` | 142 | 400 days | 0.05° | sites are revised only now and then |
| `silver_usgs_gauge_daily` | 854,427 | 26 hours | none | no geometry; rebuilt every night |
| `silver_usgs_wbd_huc12` | 83 (exact) | 10 years | 0.5° | WBD is no longer updated; un-clipped watersheds |
| `silver_usace_nsi_structures` | 1,753,891 | 730 days | 0.05° | refreshed by hand; releases are years apart |

Every contract uses `on_violation: quarantine` and a short
`required_columns` list: the geometry, the `bbox` and the columns
downstream work joins on (for example `LOWPARCELID` for parcels,
`FLD_AR_ID` and `FLD_ZONE` for flood zones).

## Decisions

**Floors are as tight as each source allows.** Matt's 80% is a starting
guess for a table you don't know yet. These tables are known: HCAD
changed by 2 parcels between releases, Overture by 0.2%, and the frozen
tables (tracts, counties, HUC12) can't change at all, so their floors are
exact. A floor that trips on good data costs little: the lake keeps last
night's data, and the floor is a one-line edit.

**Freshness measures the silver file's age, not the source's release
date.** Silver is only rebuilt when bronze changes, so for most tables
the check really asks "has the source published anything lately?"

**A freshness failure stops the whole nightly run,** including gauge
daily, which gets new data every night. So limits are long wherever a
failure would only be a reminder: 70 days for Overture (not 45), 730 days
for NSI, and 10 years for frozen data, where the clause exists only
because the gate requires one. Gauge daily is the one table with a tight
limit: 26 hours allows one skipped rebuild, and two skipped nights in a
row turn the gate red.

**Extent slack is set per table.** Clipped layers use 0.05°. The counties
and HUC12s are kept whole, so they overhang the AOI by design; their
slack is a round number just above the largest overhang (0.73° → 1.0,
0.41° → 0.5). Either is still far too tight for wrong-CRS coordinates.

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
  know how often HCAD or FEMA really publishes.
- **Ask how each table gets rebuilt** before choosing its freshness
  limit. A table that's only rebuilt by hand, or never, will fail any
  short limit on healthy data.
- **Ask the agent to show a file's line** rather than trusting its memory
  of an answer. The counties contract was reported as 5 years when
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
