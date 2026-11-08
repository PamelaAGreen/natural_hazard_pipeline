# 07 — Idempotency and Transforms: Runbook

The prompts I ran, in order. See `README.md` in this folder for the audit,
the design and the results, and the header of
`transform/10_structures_master.sql` for the design as recorded. The kit's
numbering is kept; Prompt 6 and the cold-test solution are still to be added.

Rhythm: paste one prompt at a time, read what comes back, and don't move on
until the current one lands. Steps that write (a rebuild, a drop, a commit)
wait for my word.

## Setup (once)

- Skills at `.claude/skills/07-make-it-idempotent/`, `07-add-a-transform/`
  and `07-dev-sandbox/`.
- Steps 01 to 06 work: a gated nightly run, a cataloged lake.
- The `mgis` environment active. Nothing here needs new installs.

---

## Prompt 0 — Prime

The kit starts with a prime: read the idempotency skill, then answer in four
lines. Not run separately for this repo; the concepts were covered in the
Harris run.

## Prompt 1 — The audit, and the fixes

```
/07-make-it-idempotent

Audit every step of this repo's nightly run: both run_nightly.sh and
the Prefect flow nightly-ri in nightly_flow.py (they call the same
step scripts). Look inside the step scripts, not just the wrapper
names. Also cover the by-hand layers (usace_nsi_structures,
usgs_wbd_huc12, mrlc_land_cover), since they're rerun by hand.

Pay special attention to:
- the usgs_gauge_daily merge (it keeps existing rows and adds the
  last 90 days): is it keyed on (time_series_id, time), and what
  stops a rerun from duplicating rows, including duplicate or NULL
  keys inside a download? For reference, the Harris repo
  (~/Desktop/Career/Python/spatial_pipeline_agent) fixed this in
  commit "Gauge daily: fail on duplicate or NULL keys in a download";
  say whether this repo has that fix.
- fema_nfhl: it downloads one ZIP per AOI county and combines them,
  then silver merges same-ID rows. Is the combine and the merge safe
  to rerun?
- the Overture read: does it have a fixed row order, so an unchanged
  release gives an identical bronze file?

Classify, report the table, fix nothing yet.
```

**Should happen:** a table (step, class, safe to rerun, why) that comes from
reading the step scripts, not the wrapper names. Almost everything is a replace
and safe. The gauge daily merge is keyed on `(time_series_id, time)` but has no
check for NULL or duplicate keys in a download, and this repo does not have the
Harris fix. FEMA's combine and merge are safe. The Overture read has no
`ORDER BY`. The agent changes nothing.

The agent also checked the data: bronze and silver gauge daily were clean
(182,885 rows, 0 NULL keys, 0 duplicate keys), so the holes were latent, not
live. Then the fixes, which I asked for after reading the table:

```
First, show me the two nightly_flow.py serve processes (PID, start
time and terminal) so I can stop one. Don't stop either yourself.

Then fixes 1 and 2: fail loudly on NULL or duplicate keys in the
gauge daily download (print the offending keys, leave bronze
untouched, no deduplication), and add ORDER BY id to the Overture
read. Show me both diffs, run bash -n, then commit with the message
"Gauge daily key check; fixed row order for Overture".

Then 3: run the series catalog ingest twice and show me what differs
between the two files (row order or values). Don't fix it yet.
```

**Should happen:** a table of the two processes with PID, start time and
terminal; two diffs in `scripts/01_ingest_bronze.sh`; `bash -n` passes; one
commit. The series catalog run shows what differs. It was one value, a
`last_modified` the source had moved, so there was nothing to fix.

## Prompt 2 — The double-run proof

```
For PIDs 13050 and 77877, show me each process's working directory
(lsof -p <PID> | grep cwd), so I can see which repo each runs from.
Don't stop either.

Also commit the three .claude/skills/07-* folders with the message
"Add the 07 skills".

Then show me the commands for the double-run proof, and after I
approve them, run it: ./run_nightly.sh twice, comparing per-table row
counts, the gauge daily duplicate-key count, and column hashes (not
file bytes). Say IDEMPOTENT or DRIFT FOUND.
```

Then, after the commands were shown:

```
Go, with the backup. One correction: PID 13050 is the Harris repo's
own flow, deployment "nightly", not "nightly-ri"; the Prefect UI shows
both. Don't touch it.
```

**Should happen:** the agent shows the commands first (a backup of bronze,
silver, catalog and lake into the scratchpad, a read-only snapshot script, the
two runs, the comparison), then runs them. One process runs from this repo and
one from the Harris repo, so they are not a collision.

**Should happen, the result:** `IDEMPOTENT`. Before to run 1 differs only in the
lake snapshot id (23 to 24), because the Overture file's bytes changed once
with the new `ORDER BY`. Run 1 to run 2 differs in nothing. Run 2 logs every
layer "unchanged" and rebuilds nothing. Counts and column hashes, not bytes.

## Prompt 3 — Design the structures master (me, then the agent)

The kit designs a parcel master here. Mine is NSI structures matched to
Overture buildings, in four parts.

**3a. The facts, read-only, before I designed anything:**

```
Delete the backup in the scratchpad.

Then, before I design the NSI transform, read-only facts:
- Is NSI's fd_id unique and never NULL in silver? Is Overture's id?
- Distinct Overture class values with counts (including NULL), so I
  can decide which count as outbuildings.
- NSI ftprntid: how many are NULL, empty, or start with 'none'
  (case-insensitive), with a few example values of each.
- For NSI points whose ftprntid is not like 'none%': the distance in
  metres (in measure_crs, EPSG:5070) to the nearest Overture building
  that isn't an outbuilding, within 100 m. Show the share at 0 m
  (inside), the 50th, 90th, 95th and 99th percentiles, and how many
  have no building within 100 m.
- How many NSI points have two or more buildings at the same nearest
  distance (ties).
- For NSI points with a building within 100 m: how many buildings
  are matched by 1, 2, 3–5 and more than 5 points, with the largest
  count and an example (the building's class and its point count).
Don't build anything.
```

**Should happen:** keys unique and never NULL; the class list with counts; the
`ftprntid` kinds; and then the agent **stops and asks** which classes are
outbuildings, because every distance figure depends on that list. It does not
guess. My answer: shed, garage, garages, carport, outbuilding, roof, shelter,
pavilion, hut, kiosk and toilets are excluded; everything else counts,
including NULL, greenhouse, farm_auxiliary, barn, stable and cabin, because NSI
includes agricultural and residential structures. Distances are measured in
EPSG:5070, never in the stored 4326.

**3b. The bands, to choose `near_m`:**

```
Read-only:
- For the 22,316 matched points with distance above 0 m, show how many
  fall in each band: 0–5, 5–10, 10–20, 20–30, 30–50 and 50–100 m, and
  the 96th, 97th, 98th, 99th and 99.5th percentiles over all matched
  points.
- For the 7,128 NSI points whose ftprntid starts with 'none': the same
  bands for their distance to the nearest non-outbuilding Overture
  building (in EPSG:5070), plus how many are inside a building (0 m)
  and how many have none within 100 m.
Don't build anything.
```

**Should happen:** the band counts add up to 22,316 and 5,248, and the 98th
percentile is 21.22 m. That is where `near_m` = 20 m came from.

**3c. The design and the transform:**

```
/07-add-a-transform

transform/10_structures_master.sql, table lake.structures_master. My
design: one row per NSI structure (grain key: fd_id). Every NSI point
is kept; nothing is dropped.

Matching: each point gets its nearest Overture building, measured in
measure_crs (EPSG:5070), searching within 100 m. Outbuildings are
excluded from matching: shed, garage, garages, carport, outbuilding,
roof, shelter, pavilion, hut, kiosk, toilets (NULL class and all other
classes count, since NSI includes residential and agricultural
structures). Ties go to the lowest building id, so the result is the
same every run.

Columns: fd_id, building_id (the matched Overture id, NULL if the
nearest building is farther than near_m), dist_ovt_m (distance to the
nearest building, 0 inside, NULL if none within 100 m), no_fp
(ftprntid starts with 'none'), is_phantom (no_fp and dist_ovt_m is
NULL or greater than near_m), occtype, val_struct, val_cont,
found_ht, num_story, firmzone, geometry.

near_m = 20 m, fixed: about the 98th percentile (21.2 m) of distances
for points with a real footprint id; beyond it, distances spread thinly
to 100 m, so a point is more likely a building Overture lacks than an
offset point. At 20 m, 2,139 of the 7,128 'none' points are flagged
as phantoms. Phantoms are flagged, not dropped. Record these numbers
and the NSI FAQ link
(https://www.hec.usace.army.mil/confluence/nsi/technicalreferences/latest/frequently-asked-questions)
in the header.
```

**Should happen:** my design written into header comments verbatim, one
`CREATE OR REPLACE TABLE lake.structures_master` below, `transform.sh` created,
and the wiring shown as a diff and not applied. Before anything is written to
the lake, the agent runs the SELECT in memory and checks the grain (500,844
rows, 500,844 keys), the 2,139 phantoms and the 21.22 m.

**Adaptation:** the first trial used scalar subqueries in the join conditions
and ran for more than 10 minutes, so the agent stopped it and rewrote the SQL
with the grid cell as plain columns; the check then passed. Also, the kit's
`transform.sh` uses `.read $f` inside `duckdb -c`, which fails with a parser
error, so the file's SQL is embedded with `$(cat "$f")`.

**3d. Wire it, add the skip, fix the template:**

```
1. Apply the wiring, including the run_nightly.sh header comment.
2. Add a skip to transform.sh, as in my Harris repo: fingerprint each
   transform (a hash of its SQL file plus the data-file list of every
   lake table it reads), record it in
   data/catalog/transform_checksums.tsv, rebuild only if it differs,
   was never recorded or the output table is missing, and support
   --force. Also move transform.sh to the repo root, as in Harris.
3. Fix the transform.sh template in
   .claude/skills/07-add-a-transform/SKILL.md: replace the .read
   line with the $(cat "$f") approach.
Show me the diffs. Then run ./transform.sh twice: the first builds
lake.structures_master (grain check, row count, the two sample rows,
column hashes); the second should skip with no new snapshot. Then
--force once and compare the hashes. Commit with the message
"Transform: structures master, one row per NSI structure".
```

**Should happen:** the diffs for `run_nightly.sh`, `nightly_flow.py`,
`transform.sh` and the skill. Run 1 rebuilds (snapshot 25). Run 2 prints
"inputs unchanged since snapshot 25, skipped", with no new snapshot. `--force`
rebuilds (snapshot 26) with the same column hash. Grain: 500,844 rows,
500,844 distinct `fd_id`.

## Prompt 4 — Catch a fan-out on purpose

```
Fan-out drill. Run a dev version of the structures master that joins
each NSI point to EVERY non-outbuilding Overture building within
near_m (20 m), instead of only the nearest one, writing to
lake.dev_structures_master. Run it from the scratchpad, not
transform/, so the nightly never sees it and no fingerprint is
recorded. Then run the grain check (rows against distinct fd_id) on
both tables, show me what the fan-out looks like (how many points
matched more than one building, the worst case, and one example),
and drop lake.dev_structures_master afterwards.
```

**Should happen:** the dev table has more rows than distinct `fd_id` and the
real table does not: 1,108,263 rows against 500,844 keys. 285,380 points
(56.98%) matched more than one building, and the worst case matched 16. The
exit code is clean, and `SUM(val_struct)` is $433.49B against $241.41B. The
dev table is dropped, `transform_checksums.tsv` is unchanged and the working
tree is clean.

**Adaptation:** the kit's drill breaks a polygon join with a raw `ST_Intersects`.
Mine fans out by keeping every building within `near_m`, which is the same
failure by a different route.

## Prompt 5 — The sandbox drill, twice

```
/07-dev-sandbox

I want to add the current FEMA flood zone to structures_master:
fema_zone (FLD_ZONE) and fema_sfha (SFHA_TF, if the column exists in
silver_fema_nfhl) from the FEMA polygon the NSI point falls in. If a
point falls in more than one FEMA polygon, the most hazardous zone
wins (V zones, then A zones, then everything else; then the lowest
FLD_AR_ID), so there is exactly one row per fd_id. Points in no FEMA
polygon get NULL. Dev first.

In the diff, show: the grain check, how many points fell in two or
more FEMA polygons, how many are in no polygon, and a cross-tab of
NSI's firmzone against fema_zone (counts), with the share that agree
and the biggest disagreements.
```

**Should happen:** `lake.dev_structures_master` built from a copy of the real SQL
with only the FEMA join added; the code diff against the real transform; an
explained diff (same rows, two new columns, the shared columns identical to
the real table); and the agent waits for "promote" or "discard". Results: grain
clean; no point in two or more polygons; 138,987 in no polygon, of which
138,977 are out of state and 10 are in Rhode Island; 361,521 of 361,820 comparable
points agree (99.92%).

I said `promote`, with the FEMA design, including the two meanings of a NULL,
recorded in the header. The agent edited the real file, ran `./transform.sh`,
showed the grain check, dropped the dev table, and committed as "Structures
master: current FEMA flood zone".

The second sandbox:

```
/07-dev-sandbox — add in_aoi to
structures_master, true when the structure's county (the first 5
digits of cbfips) is one of the county_fips in configs/_aoi.yaml
(44001, 44003, 44005, 44007, 44009), false otherwise. Note in the
header that the codes are copied by hand from _aoi.yaml, as with
measure_crs. Dev first. In the diff, show counts by in_aoi, and the
total val_struct for in_aoi true against all rows.
```

**Should happen:** the same shape. The diff: 361,817 true and 139,027 false;
$173.39B of $241.41B for true. I said `promote` with the header text proposed,
and the commit was "Structures master: in_aoi flag for the AOI counties".

**Adaptation:** the kit's example adds a tract area. I ran two sandboxes
instead of one, each on a real question about the data.

## Prompt 6 — The morning habit, still running

```
/04-check-last-night
```

## Prompt 7 — Cold-test rehearsal (you, no agent)

Blank terminal: one transform file with design comments and
`CREATE OR REPLACE`, run twice, identical state shown, grain check clean. Ten
minutes. The property is the skill; the proof is two runs and a diff.

### My solution

To be added.

## Prompt 8 — Commit

Most of the step was committed prompt by prompt:

| Commit | Message | What |
|---|---|---|
| `73c40c8` | Gauge daily key check; fixed row order for Overture | the NULL and duplicate key check in `land_usgs_daily`; `ORDER BY id` in the Overture read |
| `2247eee` | Add the 07 skills | the three 07 skills |
| `b6ba3ec` | Transform: structures master, one row per NSI structure | `transform/10_structures_master.sql`, `transform.sh`, the nightly wiring, the skill template fix |
| `0ea9182` | Structures master: current FEMA flood zone | `fema_zone` and `fema_sfha`, with the design in the header |
| `4357c27` | Structures master: in_aoi flag for the AOI counties | `in_aoi`, with the design in the header |
| this commit | Idempotency and transforms step docs | this folder and the top-level README |

I push from Source Control.

---

## Without the agent

From the repo root, with `mgis` active:

```bash
./transform.sh           # run every transform; skip those whose inputs are unchanged
./transform.sh --force   # rebuild every transform regardless
```

The grain check, which must show `rows` equal to `keys`:

```bash
duckdb -c "LOAD ducklake; LOAD spatial;
ATTACH 'ducklake:data/catalog/groundwork.ducklake' AS lake (DATA_PATH 'data/lake/', READ_ONLY);
SELECT count(*) AS rows, count(DISTINCT fd_id) AS keys FROM lake.structures_master;"
```

The double-run comparison, shown for one table (the proof ran the same count
and hash over all eight silver tables). Run it after each of two
`./run_nightly.sh` runs and diff the output; the counts and hashes must match:

```bash
duckdb -c "LOAD ducklake; LOAD spatial;
ATTACH 'ducklake:data/catalog/groundwork.ducklake' AS lake (DATA_PATH 'data/lake/', READ_ONLY);
SELECT count(*) AS rows, sum(hash(t)::HUGEINT) AS column_hash FROM lake.structures_master t;"
```

The whole double-run proof as one script. It runs `./run_nightly.sh` twice
(61 seconds apart, so each run gets its own log), captures per-table row
counts and column hashes, the lake snapshot count and the gauge daily
duplicate and NULL key counts after each run, diffs the two captures and
prints `IDEMPOTENT` or the differences. It takes two full nightly runs:

```bash
scripts/07_double_run.sh
```

The captures stay in `data/_tmp/double_run_1.txt` and `double_run_2.txt`.
`scripts/07_double_run.sh --capture-only <file>` writes one capture without
running the pipeline (read-only).

To try a change safely, copy the transform to a scratch file, change
`lake.structures_master` to `lake.dev_structures_master` in it, run it, compare
it with the real table, then `DROP TABLE lake.dev_structures_master;`. Keep
the scratch file out of `transform/`, so the nightly never runs it. To change
the real transform, edit `transform/10_structures_master.sql`, keep the design
in its header, and run `./transform.sh`: the changed file rebuilds on its own.
