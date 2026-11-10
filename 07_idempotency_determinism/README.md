# 07 — Idempotency and Transforms

Prove the nightly run is safe to run twice, then start building derived
tables from the lake as numbered SQL files, with a grain check on every
one. Builds on the idempotency and transforms kit from
[Matt Forrest's SpatialLab (Modern GIS)](https://forrest.nyc/go/spatial-lab/).

## The idea

**Idempotent:** run a step twice and the state is the same as after one
run: no duplicate rows, no drift. **Deterministic:** the same inputs give
the same output, in the same row order, every time. They are different
properties. A step can be idempotent and still write a different row order
each night (Overture was, until the fix below).

| Step type | What it does | Rerun risk |
|---|---|---|
| **Replace** | writes a whole file, or `CREATE OR REPLACE`s a table | none by construction |
| **Append** | keeps existing rows and adds new ones | a rerun can double the data, and duplicate or NULL keys slip through |

Almost this whole pipeline replaces; steps 01 to 03 were built that way.
The danger is the one append step, and anything added since.

**The proof is the double-run test:** run the whole nightly twice, then
compare per-table row counts and column hashes (`sum(hash(<row>))`, which
ignores row order). Compare contents, not file bytes: identical rows can
produce different bytes.

**A transform** builds a derived table from lake tables, as one numbered
SQL file in `transform/` (`10_structures_master.sql` creates
`lake.structures_master`). Every file has one shape: header comments that
carry the design, then a single `CREATE OR REPLACE TABLE lake.<name>`.
It reads lake tables by name, never files. `transform.sh` runs the files
in order.

**The grain check** runs on every transform:

```sql
SELECT count(*) AS rows, count(DISTINCT fd_id) AS keys FROM lake.structures_master;
```

If `rows` is not `keys`, a join multiplied rows: a wrong answer with a
successful exit code.

## What's in here

```
07_idempotency_determinism/
├── README.md                                 ← this overview, the design, results
└── 07_idempotency_determinism_runbook.md     ← the prompts, in order
```

Used by this step (elsewhere in the repo):

- `transform/10_structures_master.sql`: the transform. Its header holds the
  design, verbatim.
- `transform.sh` (repo root): runs every `transform/NN_*.sql` in order, and
  skips one whose inputs have not changed.
- `data/catalog/transform_checksums.tsv` (not in git): the fingerprint of
  each transform's last run.
- `scripts/01_ingest_bronze.sh`: the gauge daily key check and the Overture
  row order.
- `run_nightly.sh` and `nightly_flow.py` (repo root): both run
  `./transform.sh` after the refresh.
- `.claude/skills/07-make-it-idempotent/`, `07-add-a-transform/`,
  `07-dev-sandbox/`: the agent skills. The transform template in
  `07-add-a-transform` was changed (see Decisions).

## The nightly run now

```
ingest ──▶ optimize ──▶ contract gate ──▶ refresh lake ──▶ transform
```

`run_nightly.sh` chains `./transform.sh` after `./refresh_lake.sh`, and
`nightly_flow.py` has a `transform` task after `refresh lake`.

`transform.sh` skips a transform when nothing it depends on has changed. The
fingerprint is a hash of the SQL file plus the data-file list of every lake
table the SQL reads (a rewritten table gets a new data file). It rebuilds when
the fingerprint differs, was never recorded, or the output table is missing.
`./transform.sh --force` rebuilds every transform.

After editing `nightly_flow.py`, restart the Prefect serve process; the new
`transform` task is not in a process started earlier.

## The audit

I classified every step of the nightly run by reading the step scripts, not
the wrapper names, and covered the three layers rerun by hand.

| Step | Class | Safe to rerun | Why |
|---|---|---|---|
| `overture_buildings` | Replace | yes | whole file rewritten; had no `ORDER BY`, so bytes depended on DuckDB's default row order (fixed below) |
| `fema_nfhl` | Replace | yes | every county ZIP is downloaded again and combined into a new file; never reads its previous output. Silver is rebuilt from bronze and merges same-`FLD_AR_ID` rows (8,347 bronze rows, 8,346 silver) |
| `census_tracts`, `tiger_counties`, `usfs_wildfire`, `usgs_gauge_locations` | Replace | yes | whole file replaced; a byte-identical file is kept and logged "unchanged" |
| `usgs_gauge_series_catalog` | Replace | yes | rows are stable (391), but it never logged "unchanged" in the 8 runs in the log: running it twice showed one row's `last_modified` had moved, and two runs minutes apart were byte-identical. It has no silver layer, contract or lake table |
| `usgs_gauge_daily` | Append (keyed merge) | yes on clean data; two holes | see below |
| `optimize.sh` | Replace | yes | `--if-changed` skips on file age; writes a `.tmp` first. A `.tmp` left by a killed run makes the next run fail loudly |
| `checks.sh` | Read-only | yes | its one write, the quarantine copy, is named by date and overwritten the same day |
| `refresh_lake.sh` | Replace | yes | skips when the silver checksum matches, else `CREATE OR REPLACE`; `expire` expires nothing the second time |
| `usace_nsi_structures` (by hand) | Replace | yes | whole file from one request; the API's row order is not pinned |
| `usgs_wbd_huc12` (by hand) | Replace | yes | paged with `ORDER BY objectid`; the count is checked against the service |
| `mrlc_land_cover` (by hand) | Replace | yes | whole COG; a new year writes a new file |

**The gauge daily merge** keeps existing rows and re-downloads the last 90
days. It is keyed on `(time_series_id, time)`: an anti-join drops the old copy
of each downloaded row, then the new rows are added. On a clean download a
rerun adds nothing. Two holes:

1. **A NULL key never matches the anti-join.** A NULL-key row already in
   bronze is kept, and its new copy is added again, so it grows every night.
2. **A duplicate key inside a download goes in twice.** The count is stable on
   reruns, but the duplicate reaches silver and the lake, and the contract
   cannot test uniqueness.

Neither was happening: at audit time bronze and silver had 182,885 rows with
0 NULL keys and 0 duplicate keys. The fix (`73c40c8`) checks the download
before the merge and fails with the first 20 offending keys, leaving bronze
untouched. It deduplicates nothing. One rarer path, a backfill year
overlapping the 90-day window, I found by reading the script and did not
trigger.

**The Overture row order.** `id` is unique and never NULL (630,131 of 630,131),
so `ORDER BY id` gives a total order. The same commit added it. The file's bytes
changed once; its rows and column hash did not.

## The double-run proof

`./run_nightly.sh` twice, with a snapshot of counts and column hashes before,
between and after (bronze, silver and lake rows for the eight silver tables,
the gauge daily NULL and duplicate key counts in all three, and the lake
snapshot id).

| Comparison | Result |
|---|---|
| before → run 1 | identical except the lake snapshot id (23 → 24): Overture's one-time byte change, from the new `ORDER BY` |
| run 1 → run 2 | **no differences**; every layer logged "unchanged", no silver rebuild, no new snapshot |

Both runs exited 0 with the gate green. **IDEMPOTENT.**

## The structures master

### The facts the design rests on

All from silver, read-only, before the design:

- **Keys:** NSI `fd_id` is unique and never NULL (500,844 rows); Overture
  `id` too (630,131).
- **Overture classes:** 65 named classes plus NULL. NULL is 490,121 of
  630,131; `house` 98,053; `shed` 22,047; `garage` 8,466.
- **NSI `ftprntid`:** 0 NULL, 0 empty, 7,128 start with `none` (for example
  `none_100007`), 493,716 are real ids (for example `09150_100`).
- **Distance to the nearest non-outbuilding, within 100 m, for the 493,716
  real-id points:** 492,336 have a building and 1,380 have none. 470,020 are
  inside one (95.20% of all, 95.47% of matched). Percentiles over the matched
  points: 50th, 90th and 95th are 0.0 m; 96th 0.69, 97th 8.24, **98th 21.22**,
  99th 44.06, 99.5th 62.60 m.
- **Ties at the same nearest distance:** 28 points, all at 0 m (inside two
  overlapping footprints).
- **Points per building:** 435,928 buildings get 1, 16,196 get 2, 4,005 get
  3 to 5, 920 get more than 5. The most is 43, on a building with a NULL class.
- **The 22,316 matched real-id points above 0 m, by band:** 0–5 m 6,226;
  5–10 m 2,046; 10–20 m 3,755; 20–30 m 2,760; 30–50 m 3,543; 50–100 m 3,986.
- **The 7,128 `none` points:** 1,562 inside a building, 5,248 within 100 m
  but outside, 318 with none within 100 m. By band: 1,545; 943; 939; 556; 653;
  612.

### The design, as recorded in the SQL header

Table `lake.structures_master`, **one row per NSI structure (grain key
`fd_id`)**. Every NSI point is kept; nothing is dropped.

**Matching.** Each point gets its nearest Overture building, measured in
`measure_crs` (EPSG:5070), searching within 100 m. Outbuildings are excluded
from matching: shed, garage, garages, carport, outbuilding, roof, shelter,
pavilion, hut, kiosk, toilets. NULL class and every other class count, since
NSI includes residential and agricultural structures. Ties go to the lowest
building id, so the result is the same every run.

**`near_m` = 20 m, fixed.** About the 98th percentile (21.2 m) of distances
for points with a real footprint id. Beyond it, distances spread thinly to
100 m, so a point is more likely a building Overture lacks than an offset
point.

**Phantoms.** `is_phantom` is a `none` point whose nearest building is farther
than `near_m` or absent. At 20 m, 2,139 of the 7,128 `none` points are
phantoms. They are flagged, not dropped. The header also links the
[NSI FAQ](https://www.hec.usace.army.mil/confluence/nsi/technicalreferences/latest/frequently-asked-questions).

**FEMA zone.** `fema_zone` (`FLD_ZONE`) and `fema_sfha` (`SFHA_TF`) come from
the FEMA polygon the point falls in (`ST_Intersects`). If a point falls in more
than one polygon, the most hazardous zone wins: V zones, then A zones, then
everything else; then the lowest `FLD_AR_ID`. A zones are matched exactly (A,
AE, AH, AO, AR, A99) because FEMA also has a zone named `AREA NOT INCLUDED`.
Points in no polygon get NULL, and a NULL has **two meanings**: the point is
outside Rhode Island, or it is in Rhode Island but in no polygon.

**`in_aoi`.** True when the first 5 digits of `cbfips` are one of the
`county_fips` in `configs/_aoi.yaml` (44001, 44003, 44005, 44007, 44009),
false otherwise. The codes are copied by hand from the YAML, as with
`measure_crs`.

| Column | What it is |
|---|---|
| `fd_id` | NSI structure id, the grain key |
| `building_id` | matched Overture id; NULL if the nearest building is farther than `near_m` |
| `dist_ovt_m` | metres to the nearest building (0 = inside); NULL if none within 100 m |
| `no_fp` | `ftprntid` starts with `none` (case-insensitive) |
| `is_phantom` | `no_fp` and (`dist_ovt_m` NULL or above `near_m`) |
| `occtype`, `val_struct`, `val_cont`, `found_ht`, `num_story`, `firmzone` | from NSI as they are |
| `fema_zone`, `fema_sfha` | from the FEMA polygon, as above |
| `in_aoi` | the structure's county is an AOI county; never NULL |
| `geometry` | from NSI as it is |

NSI wins every attribute and the geometry; Overture supplies only
`building_id` and `dist_ovt_m`; FEMA supplies only `fema_zone` and
`fema_sfha`.

Step 08 added seven columns (`huc12`, four population columns, `fema_subty`,
`flood_band`); see [`08_spatial_joins/README.md`](../08_spatial_joins/README.md).

## Decisions

**Compare contents, not bytes.** Counts and column hashes are the honest
comparison for idempotency. Byte identity is checked separately, at ingest.

**Fail loudly on bad keys, don't repair them.** The gauge check prints the
keys and stops. Deciding which duplicate is right is not the ingest's job.

**Measure before choosing the threshold.** `near_m` came from the percentiles
of real data, not a guess. The outbuilding list was my call after seeing the
class counts.

**Flag, don't drop.** Phantoms, out-of-state structures and FEMA NULLs are all
kept in the table and marked.

**One change at a time, dev first.** The FEMA zone and `in_aoi` each went to
`lake.dev_structures_master` first, were compared with the real table, and
were promoted only after a "promote". The dev table was dropped each time.

**The transform skip follows my Harris County repo.** `transform.sh` lives at
the repo root, as the other nightly steps do.

**`.read` does not parse inside `duckdb -c`.** The kit's `transform.sh`
template used it; `transform.sh` embeds the file with `$(cat "$f")`, and I
fixed the template in `07-add-a-transform`.

## Results

**Grain and counts** (`lake.structures_master`, 2026-11-07)

| Check | Result |
|---|---|
| Rows / distinct `fd_id` / extra rows | 500,844 / 500,844 / **0** |
| `none` points / phantoms | 7,128 / **2,139** (318 with no building within 100 m, 1,821 farther than 20 m); 0 phantoms among real ids |
| Matched within 20 m (`building_id` set) | 487,036 |
| `building_id` NULL | 13,808: 12,110 between 20 and 100 m, 1,698 with none within 100 m |
| Inside a building (0 m) | 471,582 |

**The skip.** `./transform.sh` run three times, on the table's first version
(before the FEMA and `in_aoi` columns):

| Run | Result | Snapshot | Column hash |
|---|---|---|---|
| 1 | rebuilt | 25 | 4616273551652052425962208 |
| 2 | **skipped**: "inputs unchanged since snapshot 25" | none added | same |
| `--force` | rebuilt | 26 | same |

**Fan-out drill.** A dev copy that joined every non-outbuilding building within
20 m, instead of the nearest: 1,108,263 rows for 500,844 keys (607,419 extra).
285,380 points (56.98%) matched more than one building; 201,656 matched one,
13,808 none. The worst was 16 buildings, for one `RES2` structure (all class
`house`, 0.0 to 19.12 m). `SUM(val_struct)` was $433.49B against $241.41B in
the real table. Same exit code, wrong answer. Dropped afterwards.

**FEMA zone sandbox.** Grain stayed clean (500,844 / 500,844). No point fell in
two or more FEMA polygons, so the ranking rule has not decided a case. 138,987
points are in no polygon: 138,977 are outside Rhode Island (Connecticut planning
regions 09150 and 09180, Massachusetts counties 25005, 25021, 25027, by
`cbfips`) and 10 are in Rhode Island (1 in 44001, 9 in 44007).

NSI `firmzone` (rows) against `fema_zone` (columns):

| NSI \ FEMA | no polygon | A | AE | AO | VE | X |
|---|---|---|---|---|---|---|
| X | 135,407 | 54 | 65 | 0 | 0 | 347,691 |
| AE | 2,677 | 0 | 11,353 | 0 | 0 | 107 |
| A | 366 | 370 | 0 | 0 | 0 | 73 |
| VE | 525 | 0 | 0 | 0 | 2,100 | 0 |
| AO | 0 | 0 | 0 | 7 | 0 | 0 |
| empty | 12 | 1 | 0 | 0 | 0 | 36 |

361,521 of the 361,820 comparable points agree (**99.92%**; 49 empty NSI values
and the no-polygon points can't be compared). The 299 disagreements, all at the
X / A or AE boundary: AE→X 107, A→X 73, X→AE 65, X→A 54. None involve V zones.
`fema_sfha` was `T` for every A, AE, AO and VE point and `F` for every X.

**`in_aoi` sandbox.**

| `in_aoi` | Structures | Share | `val_struct` | Share of value |
|---|---|---|---|---|
| true | 361,817 | 72.24% | $173.39B | 71.82% |
| false | 139,027 | 27.76% | $68.02B | 28.18% |
| all rows | 500,844 | 100% | $241.41B | 100% |

`in_aoi` true with a NULL `fema_zone` is the 10 genuine gaps. `in_aoi` false
with a zone is 50 out-of-state structures near the border inside a Rhode
Island FEMA polygon.

## Lessons

- **Replace steps need no fix; the one append step does.** The audit's value
  was finding that line, not rewriting anything else.
- **A successful exit code proves nothing about a join.** The fan-out drill
  ran clean and doubled the dollar total. The grain check caught it in one query.
- **Check who owns a process before calling it a collision.** Two `nightly_flow.py`
  processes looked like a double schedule; `lsof` showed one ran from the Harris
  County repo, with its own deployment, `nightly`.
- **The AOI is a rectangle, not a state.** 27.76% of NSI rows are in Connecticut
  or Massachusetts. Without `in_aoi` they would be inside every total.
- **Test the template, not just the code.** The kit's `.read` line fails; it only
  showed when I ran it.
- **Try the SELECT in memory before the lake.** The first trial used scalar
  subqueries in the join conditions and I stopped it after more than 10
  minutes; with the grid cell as plain columns the first real build and its
  check finished within 4 seconds (run log, 13:38:11 to 13:38:15).
- **A design that lives in the header is a design you can audit.** Every number
  above that the SQL cites, the file cites too.

## Not done here

- **The county codes are typed by hand in the SQL** (`in_aoi`). If `_aoi.yaml`
  changes, the SQL has to change too; the fingerprint does not read the YAML.
- **No per-building table.** The master has one row per structure; 21,121
  buildings received more than one point and are not summarised anywhere.
- **No imagery review of the phantoms.** A phantom is an inference from
  distance, not a confirmed missing building.
- **The gauge key check has not been fed a bad download.** It passed on real
  data in the double run.
- **A rebuild caused by a changed input table is untested.** A changed SQL file
  rebuilt the table twice (the FEMA and `in_aoi` promotions); a refreshed lake
  input has not triggered one yet. Tested in step 08: a changed
  `structures_master` rebuilt `huc12_summary` (snapshots 43 and 44), and an
  unchanged input skipped. That was a rebuilt derived table, not a silver table
  refreshed by `refresh_lake.sh`; that case I have not seen
  (see [`08_spatial_joins/`](../08_spatial_joins/)).
- **The full nightly has not run with the transform step.** `./transform.sh`
  has been run by hand.
- **The ranking rule for overlapping FEMA polygons has never fired,** because
  no point lies in two polygons.
- **Prompt 6 (the morning check) and the cold-test solution** are to be added.
