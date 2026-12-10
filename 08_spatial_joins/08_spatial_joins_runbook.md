# 08 — Spatial Joins: Runbook

The prompts I ran, in order. See `README.md` in this folder for the facts, the
design and the results, and the headers of `transform/10_structures_master.sql`
`transform/20_huc12_summary.sql` and `transform/30_huc12_occupancy.sql` for the
design as recorded. The kit's
numbering is kept; the morning check is still to be added.

Rhythm: paste one prompt at a time, read what comes back, and don't move on
until the current one lands. Steps that write (a rebuild, a drop, a commit)
wait for my word. Every change to a table the nightly reads goes to a
`dev_` table first.

## Setup (once)

- Skills at `.claude/skills/08-the-big-join/` and `08-benchmark-an-engine/`,
  plus `07-add-a-transform/` and `07-dev-sandbox/` from step 07.
- Steps 01 to 07 work: a cataloged lake, `transform.sh`, and
  `lake.structures_master`.
- The `mgis` environment active, with SedonaDB already installed. Nothing here
  needs new installs; the benchmark only checks the version.

---

## Prompt 0 — Prime

```
Read the 08 join skill. Answer in four lines: how to choose the
predicate for a spatial join, why a LEFT JOIN, how ties are broken
when zones overlap, and the grain check. Do not run anything.
```

**Should happen:** the agent reads `08-the-big-join` and answers in four lines
without running anything. The predicate is my choice, with no default: a point
inside the polygon (one zone per feature) protects the grain, and a full
intersects can match several zones and change it. A LEFT JOIN keeps every row
whose feature is in no zone, with NULL. The skill has no tie-break rule for
overlapping zones: its only protection is using one point per feature, and the
grain check catches a point that still matches two. The grain check is the row
count against the distinct key.

## Prompt 1 — The facts, read-only

```
Before I design the week 8 joins, read-only facts:

HUC12 (lake.silver_usgs_wbd_huc12):
- DESCRIBE, the row count, and whether the huc12 code is unique and
  never NULL. Is there a column for the downstream HUC12 (like tohuc)?
- Do any HUC12 polygons overlap each other (by more than a sliver)?

Structures (lake.structures_master) against HUC12:
- How many points fall in exactly one HUC12, in two or more, and in
  none? Split by in_aoi.
- How many HUC12s contain at least one in_aoi structure.

Gauges (lake.silver_usgs_gauge_locations):
- DESCRIBE and the row count. If there is a site type column, its
  distinct values with counts, so I can decide which are stream gauges.
- How many gauges fall in exactly one HUC12, in two or more, and in
  none, and how many HUC12s with in_aoi structures have at least one
  gauge.

Population (lake.silver_usace_nsi_structures):
- The names of the day and night population columns (2 AM and 2 PM,
  under and over 65), how many are NULL, and their totals for in_aoi
  structures (join to structures_master on fd_id).

Don't build anything.
```

**Should happen:** read-only queries and nothing built. HUC12: 76 rows, `huc12`
unique and never NULL, `tohuc` present with 0 NULLs, and no real overlaps (193
touching pairs, 2 with any area, the largest 0.21 m²). Structures: all 361,817
`in_aoi` and all 139,027 others in exactly one HUC12, none in zero or two; 57
HUC12s contain an `in_aoi` structure. Gauges: 507, with the site types `ST`
475, `OC-CO` 27, `ST-TS` 4, `OC` 1, each in exactly one HUC12; 51 of the 57
HUC12s have a gauge of some type. Population: `pop2amu65`, `pop2amo65`,
`pop2pmu65`, `pop2pmo65`, 0 NULLs, and `in_aoi` totals of 932,301 and 203,933
(2 AM), 897,999 and 196,934 (2 PM). I decided from this which gauge types count.

**Adaptation:** I asked for facts I could decide from before writing any SQL, as
in step 07's design prompts. The overlap is measured in EPSG:5070, not in the
stored 4326.

## Prompt 2 — HUC12 and population in the structures master

```
/07-dev-sandbox

Add to structures_master:
- huc12: the HUC12 the structure point falls in, from
  lake.silver_usgs_wbd_huc12, using ST_Within on the point. HUC12s
  don't overlap (largest overlap 0.2 m²), so there is no tie rule. A
  LEFT JOIN keeps every structure; a point in no HUC12 gets NULL.
- pop2amu65, pop2amo65, pop2pmu65, pop2pmo65 from
  lake.silver_usace_nsi_structures, joined on fd_id (unique). 2 AM is
  night, 2 PM is day.

Record in the header: the predicate and why, no tie rule because the
HUC12s don't overlap, and what the four population columns mean.

Dev first. In the diff, show the grain check, how many structures have
a NULL huc12 (by in_aoi), the population totals for in_aoi against
what I already have (2 AM: 932,301 and 203,933; 2 PM: 897,999 and
196,934), and confirm that 0 existing values changed.
```

**Should happen:** the agent checks for leftover `dev_` tables, copies the real
transform to a scratch folder with only the output renamed to
`lake.dev_structures_master`, adds the join and the columns, and builds it. The
diff: the same 500,844 rows and `fd_id` unique, five columns added, 0 NULL
`huc12` for both `in_aoi` values, the `in_aoi` population totals equal to mine,
and 0 existing values changed (every existing column compared row by row). It
waits for "promote" or "discard".

**Adaptation:** the four population columns come from the NSI row the transform
already reads, so the agent carried them in the NSI step instead of a second
join on `fd_id`, and said so. The first run of the dev SQL stopped on a missing
comma between two steps and created nothing; the agent fixed it and reran.

I said:

```
Promote. Run ./transform.sh, show me the grain check, drop the dev
table, then commit and push with the message "Structures master:
HUC12 and day/night population".
```

**Should happen:** the real file gets the dev SQL with the output renamed back,
`./transform.sh` rebuilds `structures_master`, the grain check passes (500,844
rows, 500,844 distinct `fd_id`, 0 NULL `huc12`), the dev table is dropped, and
the commit is `4e76477`.

## Prompt 3 — The HUC12 summary

```
/07-add-a-transform

transform/20_huc12_summary.sql, table lake.huc12_summary. One row per
HUC12 (grain key: huc12), all 76 HUC12s kept; one with no structures
or gauges gets 0.

Gauges: from lake.silver_usgs_gauge_locations whose point is ST_Within
the HUC12. Two counts:
- n_gauges_stream: site_type_code ST (Stream) and ST-TS (Tidal
  stream), which measure river flow.
- n_gauges_coastal: site_type_code OC-CO (Coastal), which measures
  tide and storm surge.
Ocean (OC) is left out.

Structures: from lake.structures_master, only in_aoi and NOT
is_phantom. Inside the SFHA means fema_sfha = 'T'; everything else is
outside. For inside and outside separately: structure count, sum of
val_struct, sum of val_cont, night population (pop2amu65 + pop2amo65)
and day population (pop2pmu65 + pop2pmo65).

Columns: huc12, name, areasqkm, n_gauges_stream, n_gauges_coastal, the
ten inside/outside columns, geometry.

Record in the header: the gauge types and why, the structure filters
and why, and the SFHA definition.

Run ./transform.sh. Show me the grain check (76 rows = 76 distinct
huc12), that the structure and population totals match
structures_master with the same filters, how many HUC12s have
structures inside the SFHA with no stream or coastal gauge, and the
top 5 HUC12s by value inside the SFHA with both gauge counts. Then
commit and push with the message "Transform: HUC12 summary of
structures, flood zone and gauges".
```

**Should happen:** `transform/20_huc12_summary.sql`, with my design in the header
comments, one `CREATE OR REPLACE TABLE lake.huc12_summary` below it, and lake
tables only. I gave no names for the ten inside/outside columns, so the agent
proposed them (`n_struct_in_sfha`, `val_struct_in_sfha`, and so on) in its
plan. `./transform.sh` skips transform 10 and rebuilds 20. Grain: 76 rows, 76
distinct `huc12`. The totals match `structures_master` with the same filters
(13,850 inside the SFHA, 346,681 outside; the dollar sums differ only by
floating-point order, under a cent). 4 of the 53 HUC12s with structures in the
SFHA have no stream or coastal gauge. The commit is `cad3434`.

Then I asked for a change to the header only:

```
/07-add-a-transform

transform/20_huc12_summary.sql, table lake.huc12_summary. One row per
HUC12 (grain key: huc12), all 76 HUC12s kept; one with no structures
or gauges gets 0.

Gauges: from lake.silver_usgs_gauge_locations whose point is ST_Within
the HUC12. Two counts:
- n_gauges_stream: site_type_code ST (Stream) and ST-TS (Tidal
  stream), which measure river flow.
- n_gauges_coastal: site_type_code OC-CO (Coastal), which measures
  tide and storm surge.
Ocean (OC) is left out.

Structures: from lake.structures_master, only in_aoi and NOT
is_phantom. Inside the SFHA means fema_sfha = 'T'; everything else is
outside. For inside and outside separately: structure count, sum of
val_struct, sum of val_cont, night population (pop2amu65 + pop2amo65)
and day population (pop2pmu65 + pop2pmo65).

Columns: huc12, name, areasqkm, n_gauges_stream, n_gauges_coastal, the
ten inside/outside columns, geometry.

Record in the header: the gauge types and why, the structure filters
and why, the SFHA definition, and why structures outside the SFHA are
kept as their own columns: they can still flood in larger storms but
aren't covered by FEMA flood insurance requirements, and gauges in
these subbasins matter for storms whose impacts reach beyond the SFHA.

Run ./transform.sh. Show me:
- the grain check (76 rows = 76 distinct huc12)
- that the structure and population totals match structures_master
  with the same filters
- how many HUC12s have structures inside the SFHA with no stream
  gauge, and the same for structures outside the SFHA
- the top 5 HUC12s by value inside the SFHA, and the top 5 by value
  outside the SFHA, each with both gauge counts
Then commit and push with the message "Transform: HUC12 summary of
structures, flood zone and gauges".
```

**Should happen:** the agent edits only the header, adding the paragraph on why
the outside-SFHA structures get their own columns; the SQL logic is unchanged.
`./transform.sh` skips transform 10 and rebuilds 20 (the header is part of the
fingerprint). The same grain and totals: 76 and 76, with the totals matching.
5 of 53 HUC12s with structures in the SFHA have no stream gauge, and 6 of 56
with structures outside it. The top 5 inside the SFHA start with Lower East
Passage ($864.1M, no gauges). The commit is `3ad8604`, with the same message as
the first.

## Prompt 4 — The benchmark

```
Benchmark the structures × HUC12 point-in-polygon join (500,844
structure points, ST_Within 76 HUC12 polygons, LEFT JOIN) in DuckDB
and SedonaDB on the same inputs. Export the inputs from the lake to
data/export/ first, so both engines read the same files. SedonaDB is
already installed in mgis; check the version only, don't install
anything. Run each engine 3 times, report the median time, and confirm
both give the same row count and the same huc12 for every fd_id. Note
the laptop context (rows, seconds). Don't change any transform.
```

**Should happen:** the agent checks that `data/export/` is absent and git-ignored,
and prints the versions (DuckDB 1.5.6, SedonaDB 0.5.0) and the machine (Apple M1
Pro, 10 cores, 16 GB). It exports `structures_for_bench.parquet` (500,844 rows)
and `huc12_for_bench.parquet` (76 rows) as zstd GeoParquet from the lake, read
only. It probes SedonaDB's API with a `SELECT 1` and a small query, then runs
both engines on the same query, one after the other. Results, fresh process per
run: DuckDB 2.635, 2.566 and 2.581 s (median **2.58 s**), SedonaDB 0.705, 0.425
and 0.427 s (median **0.43 s**). Both return 500,844 rows with 0 `fd_id` whose
`huc12` differs. No transform changes and nothing is installed. It states no
winner.

**Adaptation:** the agent timed DuckDB with the 1.5.6 CLI, because the Python
`duckdb` module in `mgis` is 1.5.3 and the extension install would need the
network. Its first timing ran SedonaDB three times in one process: 0.727, then
0.050 and 0.045 s. The agent did not report those as join times, since the
repeats looked cached while DuckDB's were flat, and reran both engines in fresh
processes.

## Prompt 5 — The engine decision

I read the numbers and said:

```
SedonaDB was about 6x faster (0.43 s vs 2.58 s), but at under 3
seconds the gap doesn't matter for a nightly job. DuckDB stays the
engine.
```

Then I asked for it to be recorded in my words:

```
Add a short section to docs/architecture-decisions.md recording the
engine choice for the spatial joins, as of now, with the benchmark
numbers (DuckDB 2.58 s, SedonaDB 0.43 s, median of 3 fresh runs,
500,844 points × 76 HUC12s, identical results, M1 Pro). My words,
transcribed: interview me, one question at a time, and don't write
until I've answered them all. If the file doesn't exist, tell me and
stop. Show me the diff before committing, then commit and push with
the message "Architecture decisions: engine for spatial joins".
```

**Should happen:** the agent checks the file exists, reads it for the format
(`box → stated why`, quoted), and asks one question at a time, writing nothing
until I have answered. Question 1: which engine runs the spatial joins, and why
over SedonaDB. My answer:

```
DuckDB. SedonaDB was about 6x faster, but the join takes under 3
seconds either way, which doesn't matter for a nightly job. Keeping one
engine keeps the transforms simple: plain SQL files that read lake
tables by name. I'd revisit SedonaDB if a join gets slow, for example
one against many complex flood polygons.
```

It dropped its planned question on when to revisit, since that answer covered
it. Question 2: what the benchmark did not test. My answer:

```
Note the limits: it tested one join only, points against 76 polygons.
It didn't test a polygon-to-polygon join or a join against many
complex polygons like the FEMA zones, where Harris showed a much
bigger gap. The structures file wasn't Hilbert-sorted and the bbox
prefilter wasn't used, so both times could be faster.
```

The agent then writes a section "Engine for the spatial joins" with four
bullets (the decision, the benchmark, when to revisit, the limits), quoting my
words and adding only the numbers I gave plus the versions and join type. It
shows the diff and waits. I said:

```
Commit.
```

The commit is `254bb0a`.

## Prompt 6 — The 500-year facts, read-only

```
Read-only facts before I add the 500-year extent:
- Does lake.silver_fema_nfhl have ZONE_SUBTY? If so, its distinct
  values with counts, split by FLD_ZONE.
- How many shaded X polygons (ZONE_SUBTY = '0.2 PCT ANNUAL CHANCE
  FLOOD HAZARD') there are in each AOI county, so I can see whether
  the 500-year extent is mapped everywhere.
- For in_aoi, non-phantom structures in structures_master: how many
  have their point in a shaded X polygon, and their total val_struct
  and night population.
Don't build anything.
```

**Should happen:** `ZONE_SUBTY` exists. By zone and subtype: A, AH, AO, VE and
`OPEN WATER` have none; AE has `FLOODWAY` (143) or none; X has `0.2 PCT ANNUAL
CHANCE FLOOD HAZARD` (3,524), `AREA OF MINIMAL FLOOD HAZARD` (1,143) and `AREA
WITH REDUCED FLOOD RISK DUE TO LEVEE` (13). The table has no county column, so
the agent groups by `DFIRM_ID` (44001C to 44009C) and says that reading is its
own: every county has shaded X polygons (64, 702, 318, 1,306 and 1,134). It
notes that polygon counts do not show coverage, and offers to measure area.
Structures in shaded X, `in_aoi` and not phantom: 13,300, worth $7.07B, with
33,031 people at night; none of them also sits in an A or V polygon.

## Prompt 7 — The flood band in the structures master

```
/07-dev-sandbox

Add to structures_master, from the same FEMA polygon that already
gives fema_zone (no new join):
- fema_subty: that polygon's ZONE_SUBTY.
- flood_band:
  'SFHA' when fema_sfha = 'T';
  '0.2 PCT' when fema_zone = 'X' and fema_subty is '0.2 PCT ANNUAL
  CHANCE FLOOD HAZARD' or 'AREA WITH REDUCED FLOOD RISK DUE TO LEVEE';
  'OUTSIDE' for everything else, including no FEMA polygon.

Record in the header: the 0.2% annual-chance ("500-year") extent
is the SFHA plus shaded X; levee areas count as shaded X because
FEMA maps them that way; and why the band matters (structures
outside the SFHA can still flood in larger storms).

Dev first. In the diff, show the grain check, counts and val_struct
by flood_band for in_aoi non-phantom structures (the 0.2 PCT count
should be about 13,300 plus any levee structures), how many
structures are in levee areas, and confirm 0 existing values changed.
```

**Should happen:** a dev copy that adds `ZONE_SUBTY` to the existing FEMA
polygon step and the `CASE` for the band, with no new join, and the polygon
ranking unchanged. The diff: 500,844 rows with `fd_id` unique, two columns
added, `flood_band` never NULL, and 0 existing values changed (all 19
existing columns besides the key, compared row by row). For `in_aoi` and not phantom: SFHA 13,850, 0.2 PCT 13,859
(13,300 plus 559 levee structures) and OUTSIDE 332,822, with 559 structures in
levee areas. It waits for "promote" or "discard".

A write-up error, and the check I asked for:

```
Before promoting: the SFHA zone counts (A 425 + AE 11,418 + AO 7 +
VE 2,100 = 13,950) don't match the SFHA band (13,942), and the
all-rows breakdown totals 500,836, not 500,844. Find the 8 missing
structures: show their fd_id, fema_zone, fema_subty, fema_sfha,
flood_band and in_aoi. Don't change anything yet.
```

**Should happen:** the agent checks its own arithmetic first, then queries the
dev table. There are no missing structures. The SFHA band is 13,950, equal to
`fema_sfha = 'T'` and to the four zones, with 0 rows in one and not the other;
the agent had written 13,942, an addition mistake in its write-up. The bands
over all 500,844 rows are SFHA 13,950, 0.2 PCT 13,902 and OUTSIDE 472,992, and
they total 500,844. The agent also corrects a second wrong figure, a split of
13,902 into shaded X and levee (it is 13,343 and 559). The data was right; the
write-up was not. It changes nothing.

Then:

```
Promote. Run ./transform.sh, show me the grain check and the counts by
flood_band from the real table, computed by query, not by hand. Drop
the dev table, then commit and push with the message "Structures master:
0.2% annual-chance flood band".
```

**Should happen:** `./transform.sh` rebuilds `structures_master` (snapshot 43) and
also `huc12_summary` (snapshot 44), because its input table changed. Grain:
500,844 rows, 500,844 distinct `fd_id`, 0 NULL `flood_band`. The counts by band
come from a query, with the total row from the same query. The real table
matches the dev table on the new columns. The dev table is dropped and the
commit is `8230b92`.

## Prompt 8 — Three bands in the HUC12 summary

```
/07-dev-sandbox

Change huc12_summary from two groups (inside and outside the SFHA) to
three, using flood_band from structures_master: SFHA, 0.2 PCT and
OUTSIDE (outside both). Same five measures for each group: structure
count, val_struct, val_cont, night population, day population. Name
the columns with the prefixes sfha_, pct02_ and out_. Same filters as
now (in_aoi and not is_phantom). Gauge columns unchanged.

Update the header: the three bands and that the 500-year extent is
sfha_ plus pct02_.

Dev first. In the diff, show the grain check (76 rows), confirm by
query that the sfha_ columns equal the current inside-SFHA columns
and that pct02_ plus out_ equals the current outside-SFHA columns,
how many HUC12s have pct02_ structures and no stream gauge, and the
top 5 HUC12s by pct02_ val_struct with both gauge counts.
```

**Should happen:** a dev copy of transform 20 writing to
`lake.dev_huc12_summary`, with the bands read from `flood_band`, so no band rule
is repeated. The diff: 76 rows and 76 distinct `huc12`; ten columns replaced by
fifteen (`sfha_n_struct` and so on); the carried columns identical; the `sfha_`
columns equal to the old inside-SFHA columns, and `pct02_` plus `out_` equal
to the old outside-SFHA columns, with 0 differences in counts and population and
dollar sums within $0.001. The band counts add up to 360,531, the same as
`structures_master` under the same filters. 46 HUC12s have `pct02_` structures,
and 5 of them have no stream gauge. The top 5 by `pct02_val_struct` start with
Seekonk River-Providence River ($2.54B). The header names the three bands and
the 500-year extent. It waits for "promote" or "discard".

**Adaptation:** I gave the prefixes but not the measure names; the agent used
`n_struct`, `val_struct`, `val_cont`, `pop_night` and `pop_day` behind each
prefix, and said so.

Then:

```
Promote. Run ./transform.sh, show me the grain check, drop the dev
table, then commit and push with the message "HUC12 summary: SFHA,
0.2% band and outside".
```

**Should happen:** transform 10 skips ("inputs unchanged since snapshot 43"),
transform 20 rebuilds (snapshot 47). The grain check passes (76 and 76), the
bands total 360,531, the real table matches the dev table, the dev table is
dropped and the commit is `fb40c0d`.

## Prompt 9 — HUC12 occupancy by flood band

```
/07-add-a-transform

transform/30_huc12_occupancy.sql, table lake.huc12_occupancy. Grain:
one row per huc12 × flood_band × occ_group (grain key: those three
columns together). Only combinations that exist get a row.

Source: lake.structures_master only, no new spatial join. Same filters
as huc12_summary: in_aoi and NOT is_phantom.

occ_group: the base occtype code, the part before the first '-' (so
RES1-2SNB is RES1). If the base code is EDU1, RES6, COM6, RES5, RES2
or GOV2, occ_group is that code; everything else is OTHER.

Columns: huc12, flood_band, occ_group, n_struct, val_struct, val_cont,
pop2amu65, pop2amo65, pop2pmu65, pop2pmo65. No geometry; join to
huc12_summary on huc12 to map it.

Record in the header:
- the grain and why the table is long, not wide (new groups become
  rows, not columns);
- what each occ_group is: EDU1 schools and libraries, RES6 nursing
  homes, COM6 hospitals, RES5 dormitories and prisons, RES2
  manufactured homes, GOV2 emergency response, OTHER everything else;
- that the six groups don't overlap, so OTHER plus the six add up to
  the huc12_summary totals for each HUC12 and band;
- that EDU1 population includes staff, so it is reported as under and
  over 65, not as children;
- that the NSI students and disability fields are not used: students
  is inconsistent across school buildings, and the disability fields
  are county rates that don't fit HUC12 boundaries.

Before building, show me the distinct base occtype codes with
structure counts (same filters), and stop if any of the six groups
has 0 structures.

Then run ./transform.sh and show me:
- the grain check (rows = distinct huc12, flood_band, occ_group);
- by query, that for every huc12 and flood_band the sums over
  occ_group equal huc12_summary: n_struct, val_struct, val_cont,
  pop_night (pop2amu65 + pop2amo65) and pop_day (pop2pmu65 +
  pop2pmo65), with the number of differences;
- a table for the whole AOI: occ_group × flood_band, with n_struct
  and the four population columns;
- the top 5 HUC12s by day population (pop2pmu65 + pop2pmo65) in the
  six vulnerable groups combined, in SFHA plus 0.2 PCT, with the
  HUC12 name and n_gauges_stream.
Compute every total by query, not by hand.

Then commit and push transform/30_huc12_occupancy.sql with the message
"Transform: HUC12 occupancy by flood band".
```

**Should happen:** the agent states its plan, then lists the base occtype codes
before it writes anything: 31 distinct codes over the 360,531 structures that
pass the filters, none NULL, and all six groups present (RES2 1,489, EDU1
1,455, GOV2 188, RES6 160, COM6 91, RES5 29), so it goes on. It writes
`transform/30_huc12_occupancy.sql` with the design in the header, reading only
`lake.structures_master`. `./transform.sh` skips transforms 10 and 20 ("inputs
unchanged") and builds `lake.huc12_occupancy` (snapshot 85). The checks:

- **Grain:** 387 rows and 387 distinct `huc12`, `flood_band`, `occ_group`. 57
  HUC12s have rows, the same 57 that have structures after the filters; the 154
  OTHER rows cover all 57.
- **Reconciliation:** over all 76 HUC12s and 3 bands (228 pairs), the sums over
  `occ_group` differ from `huc12_summary` in 0 pairs for `n_struct`,
  `val_struct`, `val_cont`, `pop_night` and `pop_day`, and no occupancy row has
  no match in the summary. The groups add up to 360,531 structures.
- **The AOI table:** 20 rows, `occ_group` by `flood_band`. RES5 has no SFHA row,
  because none of its 29 structures is in the SFHA.
- **The top 5** start with Seekonk River-Providence River: 4,317 people by day
  in the six groups in the SFHA and 0.2 PCT, 43 structures, 6 stream gauges.

My AOI-table query failed once, on an `ORDER BY` the aggregate did not allow;
the agent said so and reran it. The table was not affected. Then it commits and
pushes the one file as `aef77a8`.

**Adaptation:** I said the filters are `in_aoi` and `NOT is_phantom`; the agent
also kept `huc12 IS NOT NULL`, as `huc12_summary` does, and noted it in the
header. `structures_master` has 0 NULL `huc12`, so it removes no row and the
totals still match.

## The morning check

To be added.

## The cold test

Done in my other repo (Harris County); not repeated here.

## Commits

Most of the step was committed prompt by prompt:

| Commit | Message | What |
|---|---|---|
| `7fcb504` | Add skills for benchmarking engines, setting up PostGIS, and performing spatial joins | the 08 skills |
| `4e76477` | Structures master: HUC12 and day/night population | `huc12` and the four population columns |
| `cad3434` | Transform: HUC12 summary of structures, flood zone and gauges | `transform/20_huc12_summary.sql`, two groups |
| `3ad8604` | Transform: HUC12 summary of structures, flood zone and gauges | the header: why the outside-SFHA structures get their own columns |
| `254bb0a` | Architecture decisions: engine for spatial joins | the engine choice in `docs/architecture-decisions.md` |
| `8230b92` | Structures master: 0.2% annual-chance flood band | `fema_subty` and `flood_band` |
| `fb40c0d` | HUC12 summary: SFHA, 0.2% band and outside | the three bands |
| `7db372c` | Docs: spatial joins step | this folder and the top-level README |
| `a81211d` | Docs: bring earlier steps up to date with the spatial joins | pointers and dated updates in the earlier step docs, the decisions doc and the diagram |
| `aef77a8` | Transform: HUC12 occupancy by flood band | `transform/30_huc12_occupancy.sql`, `lake.huc12_occupancy` |
| this commit | Docs: HUC12 occupancy table | Prompt 9, the results and the gold table in this folder, the diagram and the top-level README |

Each commit was pushed from Claude Code.

---

## Without the agent

From the repo root, with `mgis` active:

```bash
./transform.sh           # run every transform; skip those whose inputs are unchanged
./transform.sh --force   # rebuild every transform regardless
```

The grain checks, which must show `n_rows` equal to `keys`:

```bash
duckdb -c "LOAD ducklake; LOAD spatial;
ATTACH 'ducklake:data/catalog/groundwork.ducklake' AS lake (DATA_PATH 'data/lake/', READ_ONLY);
SELECT count(*) AS n_rows, count(DISTINCT fd_id) AS keys FROM lake.structures_master;
SELECT count(*) AS n_rows, count(DISTINCT huc12) AS keys FROM lake.huc12_summary;
SELECT (SELECT count(*) FROM lake.huc12_occupancy) AS n_rows,
  (SELECT count(*) FROM (SELECT DISTINCT huc12, flood_band, occ_group FROM lake.huc12_occupancy)) AS keys;"
```

Counts and `val_struct` by flood band, with the total from the same query:

```bash
duckdb -c "LOAD ducklake; LOAD spatial;
ATTACH 'ducklake:data/catalog/groundwork.ducklake' AS lake (DATA_PATH 'data/lake/', READ_ONLY);
SELECT coalesce(flood_band, 'TOTAL') AS flood_band, count(*) AS structures, round(sum(val_struct)) AS val_struct
FROM lake.structures_master WHERE in_aoi AND NOT is_phantom
GROUP BY ROLLUP(flood_band) ORDER BY flood_band NULLS LAST;"
```

To try a change safely, copy the transform to a scratch file, change the
output table to its `lake.dev_` name in it, run it, compare it with the real
table, then drop the dev table (`DROP TABLE lake.dev_structures_master;`).
Keep the scratch file out of `transform/`, so the nightly never runs it. To
change the real transform, edit the file in `transform/`, keep the design in its
header, and run `./transform.sh`: a changed file rebuilds on its own, and so
does a transform whose input table changed.

The benchmark. Export the inputs from the lake once, so both engines read the
same files:

```bash
mkdir data/export
duckdb -c "LOAD ducklake; LOAD spatial;
ATTACH 'ducklake:data/catalog/groundwork.ducklake' AS lake (DATA_PATH 'data/lake/', READ_ONLY);
COPY (SELECT fd_id, geometry FROM lake.structures_master ORDER BY fd_id) TO 'data/export/structures_for_bench.parquet' (FORMAT parquet, COMPRESSION zstd);
COPY (SELECT huc12, geometry FROM lake.silver_usgs_wbd_huc12 ORDER BY huc12) TO 'data/export/huc12_for_bench.parquet' (FORMAT parquet, COMPRESSION zstd);"
```

Save the two timing scripts in a scratch folder, not in the repo. DuckDB
(`bench_duckdb.sql`), one timed run per fresh process; the last line writes the
result for the comparison:

```sql
LOAD spatial;
CREATE VIEW p AS SELECT * FROM read_parquet('data/export/structures_for_bench.parquet');
CREATE VIEW z AS SELECT * FROM read_parquet('data/export/huc12_for_bench.parquet');
.timer on
CREATE OR REPLACE TEMP TABLE r AS SELECT p.fd_id, z.huc12 FROM p LEFT JOIN z ON ST_Within(p.geometry, z.geometry);
.timer off
COPY r TO 'result_duckdb.parquet' (FORMAT parquet);
```

SedonaDB (`bench_sedonadb.py`):

```python
import sys
import time

import pyarrow.parquet as pq
import sedona.db

out, runs = sys.argv[1], int(sys.argv[2])
sd = sedona.db.connect()
sd.read_parquet("data/export/structures_for_bench.parquet").to_view("p")
sd.read_parquet("data/export/huc12_for_bench.parquet").to_view("z")
query = "SELECT p.fd_id, z.huc12 FROM p LEFT JOIN z ON ST_Within(p.geometry, z.geometry)"
for i in range(1, runs + 1):
    t = time.perf_counter()
    table = sd.sql(query).to_arrow_table()
    print(f"RUN {i}: {time.perf_counter() - t:.3f} s, rows={table.num_rows}")
pq.write_table(table, out)
```

Run each three times, each in a fresh process, from the repo root (use the same
engine versions as the benchmark, or note the versions):

```bash
duckdb < bench_duckdb.sql
python -I bench_sedonadb.py result_sedonadb.parquet 1
```

Then compare the two result files; both counts must be 500,844 and every
difference count 0:

```bash
duckdb -c "SELECT count(*) AS duckdb_rows,
  count(*) FILTER (WHERE s.fd_id IS NULL) AS fd_missing_in_sedonadb,
  count(*) FILTER (WHERE s.fd_id IS NOT NULL AND d.huc12 IS DISTINCT FROM s.huc12) AS huc12_differs
FROM read_parquet('result_duckdb.parquet') d
LEFT JOIN read_parquet('result_sedonadb.parquet') s USING (fd_id);"
```
