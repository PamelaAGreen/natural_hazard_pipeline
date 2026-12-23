# 08 — Spatial Joins

Join the structures to watersheds and flood zones with point-in-polygon
joins, keep the grain, and summarize every watershed by flood band and
gauges, then split the structures in each watershed and band by occupancy
group. Benchmark the join in a second engine. Builds on the spatial-joins
kit from [Matt Forrest's SpatialLab (Modern GIS)](https://forrest.nyc/go/spatial-lab/).

*Update 2026-12-23: the Overture release update in step 10 changed the in-AOI,
non-phantom structure count from 360,531 to 360,549. The 360,531 figures below
are as built in this step; see [`10_web_map/`](../10_web_map/).*

## The idea

**A point-in-polygon join** puts each structure (a point) in the polygon that
contains it, with `ST_Within(point, polygon)`. If the polygons do not overlap,
a point lands in at most one, so one structure stays one row. **The grain** is
what one row means: here, one row per structure (`fd_id`), and one row per
HUC12. A join that multiplies rows is a wrong answer with a successful exit
code, so every transform ends with the grain check from step 07. A
**LEFT JOIN** keeps every structure: one in no polygon keeps its row, with
NULL.

**The SFHA** is FEMA's Special Flood Hazard Area, the zones with a 1% annual
chance of flooding (`fema_sfha = 'T'`: A, AE, AH, AO and V zones). **The 0.2%
band** is the area FEMA maps as shaded X: a 0.2% annual chance of flooding, the
"500-year" flood. **The 500-year extent is the SFHA plus the 0.2% band.** A
structure outside the SFHA can still flood in a larger storm, so each
structure gets a flood band:

| `flood_band` | Rule |
|---|---|
| `SFHA` | `fema_sfha = 'T'` |
| `0.2 PCT` | `fema_zone = 'X'` and the polygon's subtype is `0.2 PCT ANNUAL CHANCE FLOOD HAZARD` or `AREA WITH REDUCED FLOOD RISK DUE TO LEVEE` |
| `OUTSIDE` | everything else, including no FEMA polygon |

**Gauges** are counted per watershed in two kinds: stream gauges, which
measure river flow, and coastal gauges, which measure tide and storm surge.

## What's in here

```
08_spatial_joins/
├── README.md                       ← this overview, the design, results
└── 08_spatial_joins_runbook.md     ← the prompts, in order
```

Used by this step (elsewhere in the repo):

- `transform/10_structures_master.sql`: gained `huc12`, the four population
  columns, `fema_subty` and `flood_band`. Its header holds the design,
  verbatim.
- `transform/20_huc12_summary.sql`: a new transform, one row per HUC12.
  Its header holds the design, verbatim.
- `transform/30_huc12_occupancy.sql`: a new transform, one row per HUC12, flood
  band and occupancy group. Its header holds the design, verbatim.
- `transform.sh` (repo root): runs all three, skipping one whose inputs have not
  changed.
- `docs/architecture-decisions.md`: a new section, "Engine for the spatial
  joins".
- `data/export/` (not in git): `structures_for_bench.parquet` and
  `huc12_for_bench.parquet`, the benchmark's shared inputs, exported from the
  lake. The two timing scripts ran from a scratch folder and are not in the
  repo; the runbook's "Without the agent" has the commands.
- `.claude/skills/08-the-big-join/`, `08-benchmark-an-engine/`, and the step 07
  skills `07-add-a-transform/` and `07-dev-sandbox/`: the agent skills.

## The facts the design rests on

All read-only, before the design, rechecked by query before this was written:

- **HUC12** (`lake.silver_usgs_wbd_huc12`): 76 rows, 23 columns. `huc12` is
  unique and never NULL. `tohuc` (the downstream HUC12) exists with 0 NULLs. 0
  invalid geometries.
- **Overlaps:** 193 pairs of HUC12s touch or intersect. Only 2 pairs overlap by
  any area, and the largest is 0.21 m² (measured in EPSG:5070).
- **Structures against HUC12:** all 361,817 `in_aoi` structures and all 139,027
  others fall in exactly one HUC12; none in zero, none in two or more. 57 of the
  76 HUC12s contain at least one `in_aoi` structure.
- **Gauges** (`lake.silver_usgs_gauge_locations`): 507, by `site_type_code`:
  `ST` Stream 475, `OC-CO` Coastal 27, `ST-TS` Tidal stream 4, `OC` Ocean 1. All
  507 fall in exactly one HUC12. 51 of the 57 HUC12s with `in_aoi` structures
  have a gauge of some type.
- **Population** (`lake.silver_usace_nsi_structures`): `pop2amu65`,
  `pop2amo65`, `pop2pmu65`, `pop2pmo65` (2 AM and 2 PM, under 65 and 65 and
  over), 0 NULLs in 500,844 rows. Totals for the 361,817 `in_aoi` structures:
  2 AM 932,301 under 65 and 203,933 over; 2 PM 897,999 under and 196,934 over.

## The gold tables

### `lake.structures_master`: the new columns

Still one row per NSI structure (grain key `fd_id`); 500,844 rows. Seven
columns were added, in two promotions (`huc12` and the four population
columns, then `fema_subty` and `flood_band`), each through a dev table first:

| Column | What it is |
|---|---|
| `huc12` | 12-digit code of the HUC12 the point falls in (`ST_Within`); NULL if none. 0 NULLs |
| `pop2amu65`, `pop2amo65` | NSI estimated people at 2 AM (night), under 65 and 65 and over |
| `pop2pmu65`, `pop2pmo65` | NSI estimated people at 2 PM (day), under 65 and 65 and over |
| `fema_subty` | `ZONE_SUBTY` of the same FEMA polygon that gives `fema_zone` (no new join) |
| `flood_band` | `SFHA`, `0.2 PCT` or `OUTSIDE`, by the rule above; never NULL |

The population columns come from the NSI row itself, so they are carried in
the NSI step instead of a second join on `fd_id`.

### `lake.huc12_summary`

**One row per HUC12 (grain key `huc12`).** All 76 are kept; one with no
gauges or no structures gets 0. 21 columns:

| Columns | What they are |
|---|---|
| `huc12`, `name`, `areasqkm`, `geometry` | carried from the HUC12 |
| `n_gauges_stream` | gauges with `site_type_code` `ST` or `ST-TS`, `ST_Within` the HUC12 |
| `n_gauges_coastal` | gauges with `site_type_code` `OC-CO`; Ocean (`OC`) is left out |
| `sfha_*`, `pct02_*`, `out_*` | for each flood band, five measures: `n_struct`, `val_struct`, `val_cont`, `pop_night` (`pop2amu65 + pop2amo65`), `pop_day` (`pop2pmu65 + pop2pmo65`). Fifteen columns, for example `pct02_val_struct` |

Structures come from `structures_master`, only `in_aoi` and not
`is_phantom`, each counted in the HUC12 in its `huc12` column and the band in
its `flood_band`. The 500-year extent is `sfha_` plus `pct02_`. The three
bands together are every structure that passes the filters.

### `lake.huc12_occupancy`

**One row per `huc12` × `flood_band` × `occ_group` (grain key: those three
columns together).** Only combinations that exist get a row: 387 rows over 57
HUC12s. It is long, not wide, and has no geometry; join it to `huc12_summary` on
`huc12` to map it. 10 columns:

| Columns | What they are |
|---|---|
| `huc12`, `flood_band` | as in `structures_master`; `flood_band` is `SFHA`, `0.2 PCT` or `OUTSIDE` |
| `occ_group` | the base `occtype` code (the part before the first `-`, so `RES1-2SNB` is `RES1`) if it is one of the six below; otherwise `OTHER` |
| `n_struct`, `val_struct`, `val_cont` | structure count and the sums of `val_struct` and `val_cont` |
| `pop2amu65`, `pop2amo65`, `pop2pmu65`, `pop2pmo65` | sums of the NSI population: 2 AM and 2 PM, under 65 and 65 and over |

| `occ_group` | What it is | Structures |
|---|---|---|
| `EDU1` | schools and libraries | 1,455 |
| `RES6` | nursing homes | 160 |
| `COM6` | hospitals | 91 |
| `RES5` | dormitories and prisons | 29 |
| `RES2` | manufactured homes | 1,489 |
| `GOV2` | emergency response | 188 |
| `OTHER` | everything else (25 other base codes) | 357,119 |

Source and filters: `structures_master` only, `in_aoi` and not `is_phantom`
(and a non-NULL `huc12`, which removes nothing: 0 NULLs), with no new spatial
join. The six groups do not overlap, so for each HUC12 and band the groups add
up to the `huc12_summary` totals.

## Decisions

**No tie rule.** The HUC12s do not overlap (193 touching pairs, 2 with any
overlap, the largest 0.21 m²), and 0 of 500,844 points fall in two HUC12s. If a
point could match two, a rule would be needed; here none decides a case.

**Stream and coastal gauges are counted separately, and Ocean is left out.**
`ST` and `ST-TS` measure river flow, `OC-CO` measures tide and storm surge,
and they answer different questions. The one Ocean gauge is not in either
count. That gives 479 stream and 27 coastal gauges in the table.

**`in_aoi` and not `is_phantom` for every total.** The AOI is a rectangle, so
`in_aoi` leaves out the Connecticut and Massachusetts structures. A phantom is
a point with no building footprint that sits far from any building, more likely
a building Overture lacks than a structure there. 361,817 structures are
`in_aoi`; 360,531 remain without phantoms.

**Levee areas count in the 0.2% band.** FEMA maps them as shaded X. 559
structures are in levee areas, worth $2.45B.

**Structures outside the SFHA are kept as their own band.** They can still flood
in larger storms, but they are not covered by FEMA flood insurance
requirements. The gauges in these subbasins matter for storms whose impacts reach
beyond the SFHA.

**DuckDB stays the engine.** SedonaDB was about 6x faster, but the join takes
under 3 seconds either way, which does not matter for a nightly job. One engine
keeps the transforms plain SQL files that read lake tables by name. I would
revisit SedonaDB if a join gets slow, for example one against many complex
flood polygons. Recorded in `docs/architecture-decisions.md`.

**The band is set once, in `structures_master`.** `huc12_summary` reads
`flood_band` and does not recompute it.

**One change at a time, dev first.** The HUC12 and population columns, the flood
band and the three-band summary each went to a `lake.dev_*` table first, were
compared with the real table, and were promoted only after a "promote". Each dev
table was dropped.

**The occupancy table is long, not wide.** The grain is `huc12` × `flood_band` ×
`occ_group`. A new group becomes new rows, not new columns, so the table keeps
its shape; a wide table would need six groups × three bands × the measures,
and a column more for each new group. `huc12_summary` stays the wide table, one
row per HUC12.

**The six groups.** These six groups were chosen because they are likely to
hold people who are more vulnerable in a flood: children and staff at schools,
elderly residents of nursing homes, hospital patients, people in dormitories and
prisons, residents of manufactured homes, and the emergency responders a flood
response depends on. Everything else is `OTHER`, so every structure has a group,
and the six do not overlap.

**`EDU1` population is reported by age, not as children.** Its population
includes staff, so the table keeps under 65 and 65 and over, like every other
group, and does not call the first one children.

**The NSI `students` and disability fields are not used.** `students` is
inconsistent across school buildings, and the disability fields are county rates
that do not fit HUC12 boundaries.

## Results

**Benchmark:** 500,844 structure points `ST_Within` 76 HUC12 polygons, LEFT
JOIN, both engines reading the same GeoParquet files. Three runs each, every run
in a fresh process; medians:

| Engine | Version | Rows | Seconds (3 runs) | Median |
|---|---|---|---|---|
| DuckDB | 1.5.6 (CLI) | 500,844 | 2.635, 2.566, 2.581 | **2.58 s** |
| SedonaDB | 0.5.0 | 500,844 | 0.705, 0.425, 0.427 | **0.43 s** |

Identical results: 500,844 rows from each, 500,844 distinct `fd_id`, and 0
`fd_id` with a different `huc12`. Apple M1 Pro, 10 cores, 16 GB. The structures
file is sorted by `fd_id`, not Hilbert-sorted, and the bbox prefilter was not
used. The gap is about 6x; the engine decision is under Decisions.

**Counts by flood band** (`in_aoi`, not `is_phantom`, `lake.structures_master`):

| `flood_band` | Structures | `val_struct` | Night pop | Day pop |
|---|---|---|---|---|
| SFHA | 13,850 | $7.37B | 31,758 | 34,281 |
| 0.2 PCT | 13,859 | $9.51B | 38,920 | 56,418 |
| OUTSIDE | 332,822 | $156.02B | 1,061,293 | 1,002,632 |
| all | 360,531 | $172.90B | 1,131,971 | 1,093,331 |

The 500-year extent, SFHA plus 0.2 PCT, is 27,709 structures worth $16.88B,
with 70,678 people at night and 90,699 by day (one query over both bands). The
0.2 PCT count is 13,300 in shaded X plus the 559 in levee areas. The 3,524
shaded X polygons in the lake are spread over all five counties (`DFIRM_ID`
44001C: 64, 44003C: 702, 44005C: 318, 44007C: 1,306, 44009C: 1,134). Polygon
counts show each county has a mapped 0.2% extent; they do not show how much
of each county it covers, which I did not measure.

**Grain:** `huc12_summary` has 76 rows and 76 distinct `huc12`. Its band counts
add up to 360,531, the same as `structures_master` under the same filters.

**The gauge gaps** (HUC12s with structures in a band and no stream gauge):

| Band | HUC12s with structures | No stream gauge |
|---|---|---|
| SFHA | 53 | 5 |
| 0.2 PCT | 46 | 5 |
| OUTSIDE | 55 | 5 |

Counting stream and coastal together, 4 of the 53 SFHA HUC12s and 4 of the 46
0.2 PCT HUC12s have neither. 19 HUC12s have no structures after the filters.

**Top 5 HUC12s by `val_struct` in the SFHA:**

| HUC12 | Name | Structures | `val_struct` | Stream | Coastal |
|---|---|---|---|---|---|
| 010900040909 | Lower East Passage | 1,164 | $864.1M | 0 | 0 |
| 010900060103 | Ninigret Pond-Frontal Block Island Sound | 2,399 | $735.3M | 5 | 0 |
| 010900040908 | Lower West Passage | 1,038 | $619.1M | 7 | 0 |
| 010900040901 | Seekonk River-Providence River | 660 | $580.3M | 6 | 1 |
| 010900040702 | Barrington River-Warren River | 738 | $424.2M | 3 | 0 |

**Top 5 by `val_struct` in the 0.2% band:**

| HUC12 | Name | Structures | `val_struct` | Stream | Coastal |
|---|---|---|---|---|---|
| 010900040901 | Seekonk River-Providence River | 1,774 | $2.54B | 6 | 1 |
| 010900040502 | Woonasquatucket River | 251 | $857.2M | 11 | 0 |
| 010900040908 | Lower West Passage | 887 | $690.7M | 7 | 0 |
| 010900040702 | Barrington River-Warren River | 1,253 | $677.5M | 3 | 0 |
| 010900040909 | Lower East Passage | 903 | $571.6M | 0 | 0 |

- **Lower East Passage** has the highest SFHA value ($864.1M) and no gauges at
  all, stream or coastal.
- **Seekonk River-Providence River:** its 0.2% band value ($2.54B) is about four
  times its SFHA value ($580.3M; ratio 4.38).
- **Day population in the 0.2% band** (56,418) is higher than night (38,920).
  In the SFHA it is also higher (34,281 against 31,758); outside both bands it
  is lower (1,002,632 against 1,061,293).

**Occupancy by flood band** (`lake.huc12_occupancy`, whole AOI). Population is
the NSI estimate, 2 AM and 2 PM, under 65 (`u65`) and 65 and over (`o65`):

| `occ_group` | `flood_band` | Structures | 2 AM u65 | 2 AM o65 | 2 PM u65 | 2 PM o65 |
|---|---|---|---|---|---|---|
| COM6 | SFHA | 4 | 0 | 0 | 0 | 0 |
| COM6 | 0.2 PCT | 5 | 2 | 0 | 3 | 0 |
| COM6 | OUTSIDE | 82 | 2,365 | 439 | 5,462 | 701 |
| EDU1 | SFHA | 33 | 25 | 1 | 1,803 | 53 |
| EDU1 | 0.2 PCT | 75 | 133 | 11 | 7,620 | 210 |
| EDU1 | OUTSIDE | 1,347 | 2,641 | 135 | 193,789 | 4,976 |
| GOV2 | SFHA | 14 | 9 | 2 | 177 | 22 |
| GOV2 | 0.2 PCT | 13 | 9 | 1 | 178 | 20 |
| GOV2 | OUTSIDE | 161 | 75 | 9 | 1,595 | 138 |
| RES2 | SFHA | 298 | 199 | 127 | 58 | 101 |
| RES2 | 0.2 PCT | 92 | 59 | 42 | 19 | 37 |
| RES2 | OUTSIDE | 1,099 | 1,624 | 552 | 461 | 437 |
| RES5 | 0.2 PCT | 1 | 437 | 77 | 465 | 78 |
| RES5 | OUTSIDE | 28 | 2,618 | 387 | 3,905 | 458 |
| RES6 | SFHA | 3 | 1 | 0 | 32 | 3 |
| RES6 | 0.2 PCT | 4 | 4 | 0 | 109 | 9 |
| RES6 | OUTSIDE | 153 | 170 | 413 | 3,481 | 796 |
| OTHER | SFHA | 13,498 | 24,721 | 6,673 | 25,081 | 6,951 |
| OTHER | 0.2 PCT | 13,669 | 30,759 | 7,386 | 39,605 | 8,065 |
| OTHER | OUTSIDE | 329,952 | 863,055 | 186,810 | 613,231 | 173,202 |

RES5 has no SFHA row: none of its 29 structures is in the SFHA. **Reconciled:**
for all 76 HUC12s and 3 bands (228 pairs), the sums over `occ_group` equal
`huc12_summary` in `n_struct`, `val_struct`, `val_cont`, night and day
population, with 0 differences. The groups add up to 360,531 structures.

**Top 5 HUC12s by day population in the six groups, SFHA plus 0.2 PCT:**

| HUC12 | Name | Structures | Day pop | Stream gauges |
|---|---|---|---|---|
| 010900040901 | Seekonk River-Providence River | 43 | 4,317 | 6 |
| 010900030208 | Peters River-Blackstone River | 10 | 1,683 | 11 |
| 010900040702 | Barrington River-Warren River | 15 | 1,413 | 3 |
| 010900040502 | Woonasquatucket River | 7 | 639 | 11 |
| 010900040609 | Pawtuxet River | 15 | 485 | 6 |

In the 500-year extent, the six groups are 542 structures and 10,997 people by
day, 12.1% of the 90,699 there.

- **Manufactured homes sit in the SFHA far more than structures overall.** 298
  of the 1,489 `RES2` structures are in the SFHA (20.0%), against 13,850 of
  360,531 structures overall (3.8%): 5.2 times the share. In the 500-year extent
  it is 26.2% against 7.7%.
- **Nursing homes have few people in the NSI.** The 160 `RES6` structures have
  588 people at 2 AM (175 under 65, 413 over), 2.6 people 65 and over per home
  and 3.7 in all. A nursing home holds many more residents than that, so NSI
  likely under-counts them. The age mix is plausible: 70.2% of `RES6` night
  population is 65 and over, against 17.9% in every other group.
- **The four hospitals in the SFHA have no population.** The 4 `COM6` structures
  in the SFHA have 0 people at night and 0 by day, and the 5 in the 0.2 PCT band
  have 2 and 3. The 82 outside have 2,804 at night and 6,163 by day. The 0 is
  what NSI holds for those four, not a count of people.
- **School population is a daytime figure.** `EDU1` has 2,946 people at 2 AM and
  208,451 at 2 PM, 143 per school by day; it includes staff.

## Limits of the data

- **Purpose.** This project shows an agentic workflow built on public data. The
  results are screening-level estimates, not a vetted risk assessment.
- **NSI is for screening.** USACE says the NSI is for screening and regional
  analysis, not for structure-level accuracy or regulatory decisions, and that it
  is more reliable at larger scales. The results here are HUC12 totals for that
  reason, and single structures should not be read as exact.
- **Values are not market values.** They are depreciated replacement cost and
  exclude land. A peer-reviewed comparison found that the NSI underestimates
  structure values against local assessor data (Sanderson and Cox, 2023).
- **Population is modeled.** It is a "most likely" estimate from census blocks
  and LEHD worker data, and it leaves out shoppers, tourists and outdoor
  populations. The `RES6` numbers are an example of where it falls short.
- **Mobile homes may be undercounted.** USACE notes this, so the `RES2` share in
  the SFHA may be an underestimate.
- **Unrefined NSI can misclassify areas by priority.** Refining the locations
  and attributes reduces this (Pollack et al., 2025, preprint).

**Checks on the NSI data.** The NSI night (2 AM) population for the AOI is
1,136,234, within 3.5% of the 2020 Census count for Rhode Island (1,097,379).
17.9% of it is aged 65 and over, ranging from 15.7% to 24.3% by county. The
population is assigned to buildings from census-block totals, so one building's
numbers are an average, not its real occupants. For single-family structures
(`RES1`) the median structure value is $260,701, or $176 per sq ft. That is
depreciated replacement cost without land, so it is well below sale prices. NSI
square footage is a median 31% smaller than the USA Structures footprint times
stories, so structure values are more likely low than high, consistent with
Sanderson and Cox (2023).

Sources:

- [NSI frequently asked questions (USACE)](https://www.hec.usace.army.mil/confluence/nsi/technicalreferences/latest/frequently-asked-questions)
- [NSI technical documentation (USACE)](https://www.hec.usace.army.mil/confluence/nsi/technicalreferences/latest/technical-documentation)
- [Sanderson and Cox (2023), International Journal of Disaster Risk Reduction 93, 103755](https://par.nsf.gov/servlets/purl/10522015)
- [Pollack et al. (2025), preprint](https://doi.org/10.2139/ssrn.5575271)

## Lessons

- **Repeat runs in one process lied.** The first SedonaDB run took 0.727 s and
  the next two 0.050 s and 0.045 s, about 15x faster, which looked like caching.
  DuckDB's repeats were flat. Time fresh processes, and print every run.
- **A write-up can add numbers wrong while the data is right.** The agent's
  write-up gave the all-rows SFHA count as 13,942; the zone rows add to 13,950,
  and so does the band. The breakdown then seemed to total 500,836, not 500,844.
  I asked for the check, and the 8 "missing" structures were never missing.
  Compute totals by query, never by hand.
- **The transform skip works both ways.** Promoting `flood_band` into
  `structures_master` rebuilt it (snapshot 43), and `huc12_summary` rebuilt too
  (44), because its input table changed though its SQL did not. Promoting the
  three-band summary rebuilt only that transform; `structures_master` was
  skipped, "inputs unchanged since snapshot 43". That closes the step 07 gap, a
  rebuild caused by a changed input table. A header-only edit also rebuilds
  (snapshot 41), because the fingerprint hashes the whole file.

## Not done here

- **NOAA tide gauges for coastal flooding.** The 27 USGS coastal gauges are
  what the table has. NOAA CO-OPS tide gauges would be a new ingest.
- **Gauges one and two subbasins upstream.** That would walk `tohuc`, which
  exists with 0 NULLs but has not been checked for basins that drain out of the
  table.
- **Filtering gauges by activity or record length.** Every gauge of the chosen
  types counts, active or not.
- **Building footprints touching the SFHA.** Structures are NSI points; a
  footprint partly in the zone is not counted.
- **SedonaDB in the nightly.** DuckDB stays the engine.
- **The benchmark's limits.** One join only, points against 76 polygons. It did
  not test a polygon-to-polygon join or a join against many complex polygons
  like the FEMA zones, where Harris showed a much bigger gap. The structures
  file was not Hilbert-sorted and the bbox prefilter was not used, so both times
  could be faster.
- **The nightly has not run with `20_huc12_summary.sql`.** `./transform.sh` has
  been run by hand.
- **The morning check** is to be added, and the cold test was done in the other
  repo and is not repeated here.
