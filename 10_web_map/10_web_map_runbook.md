# 10 — Web Map: Runbook

The prompts I ran, in order. See `README.md` in this folder for the facts, the
design and the results; the card `cards/10-card-pmtiles.md`, the config
`configs/_web.yaml` and the script `scripts/10_export_web.sh` for the export;
`rules/02-web.md` for the web rules; and the headers of
`transform/40_buildings.sql` and `transform/50_aoi_outline.sql` for the two
tables added in this step, as recorded.

Rhythm: paste one prompt at a time, read what comes back, and don't move on
until the current one lands. Steps that write (a rebuild, a drop, a commit, a
tile file in `web/data/`) wait for my word. Every change to a table the nightly
reads goes to a `dev_` table first. Tiles are committed only with my word.

How to read this file. Prompts are quoted as I typed them. Where I do not have
the exact text (the arguments to a skill I started with a slash command), the
prompt says so and gives a summary, not a quote. "Should happen" is what came
back, with the numbers measured at the time; where a later prompt changed a
number, it says so. Every number in the README was re-checked by query, or
read from the files, when this was written. The commit hashes are in the table
at the end.

## Setup (once)

- Steps 01 to 08 work: a cataloged lake, `transform.sh`, and the gold tables
  `lake.structures_master`, `lake.huc12_summary` and `lake.huc12_occupancy`.
- The `mgis` environment active, with DuckDB and tippecanoe 2.79.0 in it.
- A browser, for looking at the map. The agent tested in headless Chrome only.
- A GitHub repository, with Pages set to "GitHub Actions" as its source
  (Settings, Pages). That is a setting, not a prompt.
- The skills used here: `.claude/skills/10-export-web-layers/` (written in
  Prompt 6), and from the earlier steps `01-add-a-pipeline/`,
  `02-write-optimal-geoparquet/`, `03-refresh-a-table/`, `04-check-last-night/`,
  `05-write-a-contract/`, `07-add-a-transform/` and `07-dev-sandbox/`.

---

# Part 1 — Facts, the card, the config, the script, the skill, the rules

Everything the export stands on, written before any tile was built: the facts,
the tippecanoe settings, which columns each layer keeps, the script that builds
and checks a layer, the skill that runs the script, and the rules.

## Prompt 1 — The facts, read-only

```
Read-only facts before I design the web export. Don't create or
change any files.

1. Is tippecanoe installed? If not, show me the Homebrew install
   command and wait for my OK before installing.

2. For each layer I plan to export, show the columns (name and type),
   the row count and the geometry type:
   - lake.huc12_summary (all rows)
   - lake.huc12_occupancy (no geometry; also its size as JSON)
   - lake.structures_master, in_aoi and not is_phantom
   - lake.silver_fema_nfhl, only polygons that are SFHA (SFHA_TF = 'T')
     or 0.2% (FLD_ZONE = 'X' and ZONE_SUBTY is '0.2 PCT ANNUAL CHANCE
     FLOOD HAZARD' or 'AREA WITH REDUCED FLOOD RISK DUE TO LEVEE'),
     plus their total vertex count
   - lake.silver_usgs_gauge_locations, site_type_code ST, ST-TS and
     OC-CO

3. Confirm web/ is not ignored by .gitignore, and that data/ still is.
```

**Should happen:** read-only and nothing created or installed. Tippecanoe is
installed in the `mgis` environment, not on the system PATH. Rows and geometry:
`huc12_summary` 76 (MULTIPOLYGON), `huc12_occupancy` 387 (no geometry; about
77.6 KB as JSON), `structures_master` with `in_aoi` and not `is_phantom` 360,531
(POINT), the FEMA polygons for the 100-year and 0.2% bands 7,187 (MULTIPOLYGON,
3,630,907 vertices in all), and the gauges 506 (475 `ST`, 27 `OC-CO`, 4
`ST-TS`). The agent listed the columns and types for each. `data/` is ignored by
`.gitignore`, and `web/` is not.

**Adaptation:** the describe output was cut off on the two wide tables, so the
agent said it had not confirmed their column order. Its `.gitignore` answer was
true for `web/`, but the unanchored `data/` line also hid `web/data/`; I found
that in Prompt 4.

## Prompt 2 — The card

```
Create a card for the web export in cards/, in the same format and
style as the existing GeoParquet card there. Read that card first.

It records the tippecanoe settings for each kind of web layer, with
one line of why for each setting. Check every flag against the
installed tippecanoe version (mamba run -n mgis tippecanoe --version
and --help); don't use a flag this version doesn't have.

Starting points; adjust them only if the version or the data needs
it, and tell me what you changed:
- Input: data already in EPSG:4326 from the lake, written by DuckDB
  as FlatGeobuf (or GeoJSONSeq if this tippecanoe can't read
  FlatGeobuf). Only the listed columns; dollar values rounded to whole
  dollars to keep tiles small.
- HUC12 polygons (76): zoom 7-12, keep every feature, shared borders
  kept aligned between neighbours.
- FEMA flood-zone polygons (7,187, 3.6M vertices): zoom 8-14,
  shared borders aligned, small polygons merged or dropped only at
  low zoom so tiles stay small; full detail by zoom 14.
- Gauge points (506): zoom 7-14, never dropped.
- Structure points (360,531): zoom 11-14, thinned below zoom 13 as
  needed, every point present at zoom 14.
- Every layer: a fixed layer name (-l), --force, one .pmtiles file
  per layer.
- Size targets: under 1 MB for HUC12 and gauges, under 50 MB for
  structures and FEMA each.

Show me the card, then commit and push it with the message "Card:
tippecanoe settings for the web layers".
```

**Should happen:** `cards/10-card-pmtiles.md`, in the format of the GeoParquet
card, with the flags checked against the installed tippecanoe (v2.79.0); no
tiles built. The agent reported what it changed from my starting points:
`--base-zoom=7` for the gauges (the default base zoom is the max zoom, which
would thin gauges at low zooms); `--base-zoom=13` and an explicit
`--drop-rate=2.5` for the structures; `--drop-smallest-as-needed` for the FEMA
polygons instead of coalescing, which could hand a sliver the neighbour's flood
zone; `--no-tiny-polygon-reduction` for the HUC12s so all 76 stay real polygons.
FlatGeobuf is read as is, so the GeoJSONSeq fallback was not needed. It named a
limit: the as-needed flags can also drop features at the max zoom if a tile
overflows 500 KB, so the card's verify step compares the feature count at the
max zoom with the lake. Committed as `e26f0b5`.

## Prompt 3 — The config

```
Create configs/_web.yaml: one entry per web layer. Read configs/_aoi.yaml
and one source config first, and match their style (comments, notes).

Each entry has: name, source (lake table), filter (SQL WHERE, or
none), columns (plain column names, or a column with rounding, nothing
derived), output (format and path under web/data/), layer name, and
the card section its tippecanoe settings come from
(cards/10-card-pmtiles.md).

The layers:
1. huc12: lake.huc12_summary, all rows, all columns; dollar columns
   rounded to whole dollars. PMTiles, layer huc12.
2. huc12_occupancy: lake.huc12_occupancy, all rows and columns,
   dollars rounded. JSON, not tiles: web/data/huc12_occupancy.json.
3. flood_zones: lake.silver_fema_nfhl, filter SFHA_TF = 'T' or
   (FLD_ZONE = 'X' and ZONE_SUBTY in ('0.2 PCT ANNUAL CHANCE FLOOD
   HAZARD', 'AREA WITH REDUCED FLOOD RISK DUE TO LEVEE')); columns
   FLD_ZONE, ZONE_SUBTY, SFHA_TF. PMTiles, layer flood_zones.
4. gauges: lake.silver_usgs_gauge_locations, filter site_type_code in
   ('ST', 'ST-TS', 'OC-CO'); columns id, monitoring_location_name,
   site_type_code, drainage_area. PMTiles, layer gauges.
5. structures: lake.structures_master, filter in_aoi and not
   is_phantom; columns fd_id, occtype, flood_band, fema_zone, huc12,
   val_struct (rounded), pop2amu65, pop2amo65, pop2pmu65, pop2pmo65.
   PMTiles, layer structures.

Add a header comment: the config only selects and rounds columns;
every rule (flood band, occupancy groups, filters for totals) stays in
transform/, and the flood-zone filter repeats the 0.2% band rule from
transform/10_structures_master.sql only to choose which polygons to
draw. Check each column name against the DESCRIBE output; stop and
tell me if any is missing.

Show me the file, then commit and push with the message "Config: web
layers".
```

**Should happen:** `configs/_web.yaml`, one entry per layer, with a header
saying that the config only selects and rounds columns. The agent parsed the
YAML, built each layer's `SELECT` and ran it against the lake read-only: 76,
387, 7,187, 506 and 360,531 rows, as I had said. It caught its own typo ("FLOOR"
for "FLOOD") in the flood-zone filter before the commit. A rounded column is
written as `{name: val_struct, round: 0}`, and the occupancy JSON has `layer:
none` and `card: none`. Committed as `a90a1e8`.

**Adaptation:** the agent asked whether the JSON and PMTiles output needed a
line in the rules, since rule 5 of `rules/01-rules.md` forbids GeoJSON and
similar output. That became Prompt 8.

## Prompt 4 — The script

```
Create scripts/10_export_web.sh. Read scripts/02_optimize_silver.sh
first and follow its structure: how it reads configs, how it uses its
card's settings, its usage message, temp files and safe swap-in, and
its verify step.

What it does, for one layer by name, or all:
1. Read the layer's entry from configs/_web.yaml.
2. Build the SELECT from the entry (columns, rounding, filter) and
   export it from the lake read-only with DuckDB: FlatGeobuf for
   tiled layers, JSON for huc12_occupancy. Intermediate files go in
   data/_tmp/, never in web/.
3. For tiled layers, run tippecanoe (from mgis) with the settings from
   cards/10-card-pmtiles.md for that layer's section. The card
   documents them; the script holds them, as with the GeoParquet card.
4. Write to a temp file, then move it into web/data/. A failed build
   never replaces a good file.
5. Verify and report: row count from the lake against the features in
   the output (at max zoom for tiles), file size against the card's
   target, and say plainly if either fails.

Usage: scripts/10_export_web.sh list | <layer> | all. Run from the
repo root with mgis active.

Test it on huc12 only (the smallest layer), show me the report, and
don't run the other layers yet. Then commit and push the script with
the message "Script: export the web layers".
```

**Should happen:** `scripts/10_export_web.sh list | <layer> | all`, following
`scripts/02_optimize_silver.sh`. Tested on `huc12` only: rows exported 76 = 76,
features at zoom 12 76 = 76, size 0.80 MB (843,605 bytes) under the 1 MB target.
The temp files were removed. The agent reported four findings: (1) tippecanoe
reads every integer column from FlatGeobuf as a string (`"42"`), so the script
casts integers and decimals to DOUBLE for tiled layers, and the card and config
text that said "cast to integer" was wrong; (2) `.gitignore` hides `web/data/`,
because `data/` has no leading slash; (3) the card did not say which megabyte,
so the script uses 1 MB = 1,048,576 bytes; (4) the feature-count check decodes
every max-zoom tile, which is slow for the flood zones. Committed as `af4a4fd`.

## Prompt 5 — Three small fixes

```
Three small fixes:
1. In .gitignore, change "data/" to "/data/". Then run git status and
   confirm that only web/data/ became visible and nothing else that
   should stay ignored (no lake, bronze, silver or _tmp files). Don't
   commit huc12.pmtiles yet; that comes when all the layers are built.
2. Correct the card and the config header: rounded dollars and other
   numbers are cast to DOUBLE for tiled layers (tippecanoe reads
   FlatGeobuf integers as strings), and stay integers in the JSON.
3. Add to the card that sizes use 1 MB = 1,048,576 bytes.
Show me the diff, then commit and push with the message "Track
web/data; correct number types in the web card and config".
```

**Should happen:** `.gitignore` now says `/data/`, and `git status` showed only
`web/` newly visible, with the lake, bronze, silver, `_tmp` and catalog paths
still ignored. The card and the config header now say tiled layers cast
integers, decimals and rounded values to DOUBLE and the JSON keeps integers, and
the card says 1 MB is 1,048,576 bytes. Committed as `59ea12b`. `huc12.pmtiles`
was not committed.

## Prompt 6 — The skill

```
Create a skill at .claude/skills/10-export-web-layers/SKILL.md. Read
.claude/skills/02-write-optimal-geoparquet/SKILL.md first and match
its structure: front matter (name, description with the phrases that
should trigger it), a short purpose, numbered steps, the command, the
verify block and a "This skill never" list.

What it covers:
- When to use: "export the web layers", "rebuild the map tiles",
  "export [layer] for the web", or after a gold table changed and the
  map should show it.
- Steps: read configs/_web.yaml and cards/10-card-pmtiles.md; restate
  in 3 bullets which layer(s), source table and output file; wait for
  approval; run scripts/10_export_web.sh <layer> (or all) with mgis
  active; report the script's verify lines (rows, features at max
  zoom, size against target) and stop. If a check fails, say so
  plainly and don't explain it away.
- Changing a layer (columns, filter, zooms) means editing the config
  or the card first, with my approval, never the script's output.
- This skill never: writes to the lake, reads from bronze or raw
  files, derives new columns or rules in the config (rules stay in
  transform/), puts files in web/data/ that failed a check, runs in
  the nightly flow, or commits tiles without my word.
- The wording describes the export as working for any area of
  interest; Rhode Island is the worked example.

Show me the skill, then commit and push it with the message "Skill:
export the web layers".
```

**Should happen:** `.claude/skills/10-export-web-layers/SKILL.md` in the
structure of the GeoParquet skill: front matter with the trigger phrases, a
purpose, numbered steps, the command, the verify block and a "This skill never"
list, worded for any area of interest with Rhode Island as the worked example.
The agent left the environment prefix out of the file, as `CLAUDE.md` says to.
Committed as `371beae`.

**Adaptation:** the agent also added a line crediting the pipeline roadmap the
skills format came from. This skill is mine, so I had it removed in Prompt 7.

## Prompt 7 — Commit email, and remove the credit line

```
Read-only first: show my git user.email globally and for this repo
(git config --global user.email, and git config --local user.email,
which may be empty), and the author and committer email of the last
5 commits. Don't change anything.

Then remove the line crediting Matt Forrest from
.claude/skills/10-export-web-layers/SKILL.md (this skill is mine),
and commit and push with the message "Skill: remove credit line".
After that commit, show its author and committer email.
```

**Should happen:** read-only first: the commit email settings (global, local)
and the author and committer of the last five commits. The recent commits all
used my GitHub noreply address, and an older commit, `453fb6e`, used a different
author address; the agent changed nothing. Then it removed the credit line from
the skill and committed `082729c`, and showed that the new commit has the same
noreply address as author and committer.

## Prompt 8 — The rules

```
Add the web-export rules to the rules Claude follows in this repo.
Read CLAUDE.md and the files in rules/ first. Put them where they fit
best: an existing file, or a new rules/web.md imported from CLAUDE.md
like the others. Match the existing style.

The rules:
- Web layers are exported only from lake tables (gold, plus silver for
  reference layers such as flood zones and gauges), never from bronze
  or raw files.
- Only the columns listed in configs/_web.yaml; the config selects and
  rounds, and every rule stays in transform/.
- Output is PMTiles and JSON in web/data/. This is the one exception
  to rule 5, for files meant for the browser. FlatGeobuf intermediates
  go only in data/_tmp/.
- Exports run by hand, with scripts/10_export_web.sh or the
  10-export-web-layers skill, never in the nightly flow.
- A file goes into web/data/ only after its checks pass, and tiles are
  committed only with my word.

Show me the diff, then commit and push with the message "Rules: the
web export".
```

**Should happen:** `rules/02-web.md` in the style of `rules/01-rules.md`,
imported from `CLAUDE.md` with one new `@rules/02-web.md` line. It holds the
five web rules: lake tables only, only the columns in the config, PMTiles and
JSON in `web/data/` as the one exception to rule 5, exports by hand, and a file
in `web/data/` only after its checks pass, with tiles committed only with my
word. Committed as `62b0795`.

**Adaptation:** the agent named the file `02-web.md` to follow the `01-rules.md`
numbering, and wrote rule 3 as an exception to "rule 5 in `rules/01-rules.md`"
so the two numbered lists cannot be confused.

---

# Part 2 — The first export, the flood-zone slivers and the tolerance

The first build of five layers, one of which failed its check by two polygons.
The fix was a narrow, documented tolerance, not a looser check.

## Prompt 9 — Export the other four layers

I started `/10-export-web-layers` for the four layers not built yet. The
arguments I typed are not in my record, so this is a summary, not a quote. The
agent restated the plan in three bullets (`huc12_occupancy`, `gauges`,
`flood_zones`, `structures`, each with its source table, filter and output file,
run one at a time with the script) and asked whether to go ahead. I said:

```
Yes, go ahead
```

**Should happen:** three layers passed: `huc12_occupancy` (387 rows, 0.07 MB),
`gauges` (506 features at zoom 14, 0.27 MB) and `structures` (360,531 at zoom
14, 19.88 MB). `flood_zones` failed: 7,185 features at zoom 14 against 7,187 in
the lake. The size was fine (6.99 MB), the old file was not replaced, and there
was no file in `web/data/`. The agent listed three possible causes (dropped,
collapsed sliver, a counting miss), tested none yet, and did not loosen
anything.

## Prompt 10 — Find the two missing polygons

```
Yes, find the two missing polygons, read-only (the build goes only in
data/_tmp/). For each, show its FLD_AR_ID, FLD_ZONE, ZONE_SUBTY,
SFHA_TF, area in square metres (measured in measure_crs, EPSG:5070),
vertex count, whether it's valid, and how many structures from
lake.structures_master fall inside it. Then say which cause it was:
dropped, collapsed sliver, or a counting miss. Don't change the
config, card or script, and don't loosen any check.
```

**Should happen:** the agent rebuilt the layer into `data/_tmp/` only, and found
the cause: **collapsed slivers**. The two polygons are `44005C_126` (0.1045 m²,
11 vertices, a 0.39 m by 1.87 m fragment) and `44005C_331` (7.80 m², 5 vertices,
579 m long and about 1.3 cm wide), both valid, both with 0 structures inside.
One zoom-14 pixel is about 0.45 m, and tippecanoe collapses a polygon thinner
than that. It ruled out the other two causes: a rebuild without
`--drop-smallest-as-needed` gave the same 7,185 and printed no drop message,
both polygons are missing at every zoom from 8 to 14, and the decoded IDs and
attributes matched the lake. The median polygon in the layer is 4,415 m²; 10 are
under 1 m² and 25 under 10 m², and only these two vanished. It offered three
options (filter slivers in `transform/`, a documented tolerance in the check, or
keep failing) and left the diagnostic files in `data/_tmp/` because rule 8 says
it does not delete data outside `data/bronze/`.

## Prompt 11 — A narrow tolerance

```
Go with a narrow, documented tolerance for flood_zones, not a filter:
1. The zoom-14 check may allow a missing polygon only if its area is
   under 10 m² (measured in measure_crs, EPSG:5070) and no structure
   in lake.structures_master falls inside it. Any other missing
   polygon still fails.
2. The report lists every allowed miss by FLD_AR_ID with its area, as
   "ALLOWED" lines, so they're never hidden.
3. Record the rule and its reason in cards/10-card-pmtiles.md
   (sub-pixel slivers at zoom 14 can't be drawn; 0.45 m per pixel),
   and in the skill's verify section.
Show me the diff, then rerun scripts/10_export_web.sh flood_zones and
show the report. Also delete the three diag files in data/_tmp/.
Don't commit yet.
```

**Should happen:** the script now matches each missing polygon back to its lake
row by geometry, measures its area in `measure_crs` (from `configs/_aoi.yaml`)
and counts structures inside it. A miss is allowed only under 10 m² with 0
structures inside, and printed as an `ALLOWED` line; any other miss is a `FAIL`.
More than 100 misses fails without matching. The tolerance is set only for the
flood zones in the script's card block. The card has the rule, the reason and
the pixel size; the skill's verify block lists the line. The rerun:

```text
PASS  rows exported = lake rows: 7187 = 7187
PASS  features at zoom 14: 7185 present + 2 ALLOWED misses (listed below) = lake rows 7187
ALLOWED  missing at zoom 14: FLD_AR_ID=44005C_126  area=0.1045 m2 (under 10 m2), 0 structures inside
ALLOWED  missing at zoom 14: FLD_AR_ID=44005C_331  area=7.8019 m2 (under 10 m2), 0 structures inside
PASS  size 6.99 MB (7333958 bytes) under the card's 50 MB
```

The three `diag_` files in `data/_tmp/` were deleted. Nothing was committed.

**Adaptation:** the agent said what it had not tested: the failing paths. That
is Prompt 12.

## Prompt 12 — Test the failing path, then commit

```
1. Test the failing path: rerun flood_zones with the 10 m² limit
   temporarily lowered to 1 m². Confirm that 44005C_331 (7.8 m²)
   now FAILs, the run blocks the swap, and the existing
   web/data/flood_zones.pmtiles is left unchanged (same size and
   timestamp). Then restore the limit to 10 m² and confirm the script
   is back to the committed version plus today's change.
2. Commit and push the script, card and skill changes with the
   message "Web export: allow sub-pixel flood-zone slivers, listed in
   the report".
3. Commit and push the five files in web/data/ with the message "Web
   layers: first build". Before committing, show me each file's size
   and the total.
```

**Should happen:** with the limit lowered to 1 m², `44005C_331` failed (`FAIL
missing at zoom 14: ... area=7.8019 m2 (area is not under 1 m2)`), the run
exited 1 and `flood_zones.pmtiles` was not replaced: same size (7,333,958
bytes), timestamp and SHA-1. The first test run had said "NULL structures
inside" for that polygon, a wrong reason (DuckDB's CSV output writes the
not-counted case as the string `NULL`), so the agent fixed the wording and
reran. The limit went back to 10 m². Two commits: `7f3f5eb` (script, card and
skill) and `622a57b` ("Web layers: first build", five files: `flood_zones`
7,333,958 bytes, `gauges` 278,906, `huc12` 843,605, `huc12_occupancy` 71,308 and
`structures` 20,841,670, 29,369,447 bytes in all).

---

# Part 3 — Map version 1, part 1, and the flood band labels

The map, with the subbasin choropleth, the four flood bands and the layer
toggles. The band names and the color scale took two rounds.

## Prompt 13 — Map version 1, part 1

```
Build version 1 of the map in web/, part 1. Read configs/_web.yaml
for the layer and column names, and my NYC map approach: MapLibre GL
JS and PMTiles from unpkg with pinned versions, the free OpenFreeMap
positron basemap, no build step.

Files (so it can grow later without a rewrite):
- web/index.html: layout only
- web/css/style.css
- web/js/config.js: the layers, metrics, bands, colors and labels
  in one place, so a new layer or metric is a config entry
- web/js/app.js: the map logic

Part 1 features:
1. Header: title "Flood exposure by subbasin", subtitle "Worked
   example: Rhode Island", and an About button (the panel itself comes
   in part 2).
2. Subbasin choropleth from huc12.pmtiles, colored by the chosen
   metric in the chosen band:
   - Band buttons: SFHA (100-year), 0.2% band, 500-year extent
     (SFHA plus 0.2%), Outside.
   - Metric picker: structure value, structures, night population,
     day population.
   - 5 classes, breaks computed from the data for the current choice,
     a colorblind-safe sequential palette, and a legend that updates.
3. Gauge-gap outline: a bold dashed outline on subbasins with
   structures in the chosen band and no stream gauge, with its own
   legend entry.
4. Layer toggles: flood zones (SFHA and 0.2% in two colors), gauges
   (stream and coastal as two symbols), structures (shown from zoom
   11, colored by flood band). Gauges on by default; flood zones and
   structures off.
5. hash: true, so the URL keeps the view; a layout that works on a
   phone.

Test locally: serve web/ with python3 -m http.server and tell me the
URL to open. Check the browser console for errors if you can. Show me
the files, and don't commit until I've looked at it.
```

**Should happen:** `web/index.html` (layout only), `web/css/style.css`,
`web/js/config.js` (layers, metrics, bands, colors and labels) and
`web/js/app.js`, with MapLibre GL JS 5.24.2 and pmtiles 4.5.0 from unpkg with
integrity hashes and no build step. The agent chose 5.24.2 because the newest
npm release, 6.23.1, was a new major version it could not vouch for. It also
added `scripts/serve_web.py`, because `python3 -m http.server` ignores HTTP
Range requests and the map refuses to start against it. Tested in headless
Chrome 159 only: all 16 band and metric combinations give 5 classes and a
legend; breaks are quantiles of the non-zero values read once from all 76
subbasins, so they do not change as you pan; at the time, the gauge-gap outline
marked 5 subbasins in the 100-year band and 6 in the 500-year, and 14 of the 76
had no stream gauge at all; at 390 px wide the layout is the map on top and the
controls below. Open items it named: three basemap style warnings in the console
(from OpenFreeMap, not my layers); structures in the 100-year band were blue
dots on blue flood zones; the band and metric are not in the URL; no Safari,
Firefox or real phone. Nothing committed.

## Prompt 14 — Fixes for part 1, first version

```
Fixes for part 1:
1. Rename the band buttons so the areas are clear:
   "100-year (SFHA)", "Between 100- and 500-year",
   "500-year total", "Outside both". Add a one-line hint under the
   buttons: "500-year total = 100-year plus the area between."
2. Use one shared color scale for the three flood views (100-year,
   between, 500-year total), with breaks computed from the 500-year
   total values for the chosen metric, so the same color means the
   same amount in all three. "Outside both" keeps its own scale. Say
   in the legend which scale is in use.
3. Structures layer: warm colors so they stand out from the blue
   flood zones: dark red for SFHA, orange for the 0.2% band, grey for
   outside.
Then reload the test server and tell me when to look again. Don't
commit yet.
```

**Should happen:** the band buttons were renamed, a one-line hint added, one
color scale shared by the three flood views with breaks computed from the
500-year values, "Outside both" kept its own scale, the legend says which scale
is in use, and the structures got warm colors (dark red, orange, grey). Verified
for all four metrics: the three flood views have identical breaks and colors,
and "Outside both" differs. Nothing committed.

**Adaptation:** I rewrote the wording in the next prompt, so these band names
did not last.

## Prompt 15 — Fixes for part 1, the flood band labels

```
Fixes for part 1:
1. Rename the band buttons: "100-year (SFHA)", "Additional risk in a
   500-year flood", "500-year", "Outside both". Under the buttons, add
   this hint: "100-year and 500-year include all structures within
   each flood zone. Additional risk: structures outside the 100-year
   flood zone that would flood in a 500-year flood. Many
   municipalities now plan for the 500-year flood as storms grow
   larger and more frequent." Keep the labels in config.js.
2. Use one shared color scale for the three flood views (100-year,
   additional risk, 500-year), with breaks computed from the 500-year
   values for the chosen metric, so the same color means the same
   amount in all three. "Outside both" keeps its own scale. Say in the
   legend which scale is in use.
3. Structures layer: warm colors so they stand out from the blue
   flood zones: dark red for 100-year (SFHA), orange for additional
   risk, grey for outside.
Then reload the test server and tell me when to look again. Don't
commit yet.
```

**Should happen:** the labels are now "100-year (SFHA)", "Additional risk in a
500-year flood", "500-year" and "Outside both", with the four-sentence hint
under the buttons, all in `config.js`; the same names are used in the flood-zone
and structure legend rows, so one area has one name everywhere. The shared scale
and the structure colors (dark red `#a50f15`, orange `#f28e1c`, grey) stood as
built. The legend says "Shared color scale for the 100-year, additional risk and
500-year views; breaks from the 500-year values." and that "Outside both" has a
separate scale whose colors are not comparable. The agent noted the long hint is
about five lines on a phone, which pushes the controls down, and offered a "?"
toggle. Nothing committed.

## Prompt 16 — Name the NSI points, commit, and the facts for a buildings layer

```
1. Rename the structures layer in the map so it's clearly NSI point
   data: the toggle label "NSI structures (points)", with the same
   name in the legend and in any popup or tooltip text. Keep the
   label in config.js. Reload the test server and confirm it shows.

2. Commit and push the part 1 map files and scripts/serve_web.py with
   the message "Map: subbasin choropleth, flood bands, layer toggles".

3. Then read-only facts for a buildings layer (Overture building
   outlines with NSI attributes):
   - How many Overture buildings in lake.silver_overture_buildings fall
     in the AOI counties (use the county polygons, not the bounding
     box), and their total vertex count.
   - Of those, how many have at least one NSI point in
     lake.structures_master (by building_id), and how many have none.
   - How many buildings have 2 or more NSI points, and the largest
     count.
   - How many NSI points (in_aoi, not is_phantom) have no building_id.
   - An estimate of the PMTiles size for the buildings at zoom 13-14,
     from a test build of one county into data/_tmp/ (then delete it).
   Don't create any files outside data/_tmp/.
```

**Should happen:** three things. (1) The toggle and the legend read "NSI
structures (points)" from one label in `config.js`. (2) The map files and
`scripts/serve_web.py` were committed as `738558a`. (3) Read-only facts, as they
stood with the Overture buildings at that time: 440,932 buildings in the AOI
counties (3,077,048 vertices), 327,517 with at least one NSI point and 113,415
with none, 16,290 with two or more points (the most on one building, 47), and
11,109 NSI points with no `building_id`. A test build of Providence County
alone, the densest, (203,292 buildings) came to 9.12 MB with attributes, so the
agent scaled it to about 19.8 to 20.5 MB for the whole AOI, with a largest tile
of 339 KB, and deleted the test files. Later prompts changed these numbers:
Prompt 20 shows how far off the estimate was.

---

# Part 4 — The buildings layer

`lake.buildings`, the flood band from the outline under FEMA's any-part rule,
the point-based band kept for comparison, the 1 m sensitivity, and the layer on
the map. All of Part 4 was built on Overture outlines; Part 6 switches the table
to USA Structures with the same design.

## Prompt 17 — Buildings with two or more NSI points, read-only

```
Read-only, don't create anything: for Overture buildings with 2 or
more NSI points (in_aoi, not is_phantom, joined by building_id in
lake.structures_master):
- how many have points with more than one distinct occtype, and how
  many with more than one distinct base occtype (the part before the
  first '-');
- the 10 most common combinations of base occtypes in those
  buildings, with counts;
- how many mix residential (RES) with non-residential codes;
- 3 example buildings with mixed base codes: the Overture id and
  class, and each point's fd_id, occtype and val_struct.
```

**Should happen:** no files created. At the time, 16,284 buildings had two or
more in-AOI, non-phantom points. 13,917 (85.5%) had more than one distinct
`occtype`, 12,302 (75.5%) more than one base `occtype`, and 7,199 mixed
residential (RES) with a non-residential code. The most common combination of
base codes was `RES1` alone (2,975), then `RES3A` (575) and `RES1` with `RES3A`
(547). The agent drew the design conclusion: taking one point's `occtype` would
mislabel three quarters of the shared buildings, so the layer needs a rule to
combine points.

## Prompt 18 — The buildings table

```
/07-add-a-transform

transform/40_buildings.sql, table lake.buildings. Grain: one row per
Overture building in the AOI counties (grain key: the Overture id),
from lake.silver_overture_buildings. A building touching two counties
is one row. AOI counties: the county polygons in
lake.silver_tiger_counties for the county_fips in configs/_aoi.yaml
(copied by hand, as with in_aoi; say so in the header).

NSI attributes come from lake.structures_master, only in_aoi and not
is_phantom points, joined by building_id. For buildings with several
points:
- n_nsi: number of points; val_struct, val_cont, pop2amu65,
  pop2amo65, pop2pmu65, pop2pmo65: sums.
- flood_band: the highest risk among the points (SFHA, then 0.2 PCT,
  then OUTSIDE).
- use_type: 'Residential' if every point's base occtype (the part
  before the first '-') starts with RES, 'Non-residential' if none
  does, 'Mixed' otherwise.
- occ_codes: the distinct base occtypes, sorted and comma-separated
  (for example 'COM4, RES1').
- main_occtype: the occtype of the point with the largest val_struct
  (ties: lowest fd_id).
Buildings with no NSI point: n_nsi 0, the other NSI columns NULL,
matched false.

Columns: id, class (Overture), matched, n_nsi, use_type, occ_codes,
main_occtype, flood_band, val_struct, val_cont, the four population
columns, geometry.

Record the design in the header: the grain; the combining rules and
why (highest risk because a planner needs to know if any part of a
building is in the 100-year zone; use_type and occ_codes because 75%
of shared buildings mix occupancy types, mostly mixed use, as NSI
splits a shared footprint into one point per occupancy); and that NSI
points with no building (11,109) stay on the NSI points layer.

Run ./transform.sh. Show me:
- the grain check: rows = distinct id = 440,932;
- matched 327,517 and unmatched 113,415;
- sum of n_nsi = in_aoi, non-phantom NSI points with a building_id,
  by query;
- buildings by use_type, and by flood_band with total val_struct.
Then commit and push with the message "Transform: buildings with NSI
attributes".
```

**Should happen:** `transform/40_buildings.sql` with my design in the header
(grain, county codes copied by hand from `configs/_aoi.yaml`, the combining
rules and why), and `lake.buildings` built by `./transform.sh` as snapshot 97,
committed as `bdc216f`. At the time: 440,932 rows = 440,932 distinct `id`;
327,474 matched and 113,458 unmatched; the sum of `n_nsi` equal to the in-AOI,
non-phantom points with a `building_id`, 349,422, by query. The agent did not
run the double run the skill asks for, because `--force` would also rebuild the
other three tables.

**Adaptation:** the counts I had typed (327,517 and 113,415) counted a building
as matched if any row in `structures_master` pointed at it; my own spec uses
only in-AOI, non-phantom points, which gives 327,474. 43 buildings explain the
difference.

## Prompt 19 — The outline-based flood band, dev first

```
/07-dev-sandbox

Add an outline-based flood band to lake.buildings, following FEMA's
rule that a building is in the flood zone if any part of it touches
the zone (no minimum overlap), and keep the point-based band beside
it for comparison.
- Rename the current flood_band to flood_band_nsi (values unchanged:
  the highest-risk band among the building's NSI points; NULL for
  unmatched buildings).
- New flood_band: 'SFHA' if the outline intersects any
  lake.silver_fema_nfhl polygon with SFHA_TF = 'T'; else '0.2 PCT' if
  it intersects a polygon with FLD_ZONE = 'X' and ZONE_SUBTY '0.2 PCT
  ANNUAL CHANCE FLOOD HAZARD' or 'AREA WITH REDUCED FLOOD RISK DUE TO
  LEVEE'; else 'OUTSIDE'. Every building gets one, matched or not.
- Use a bbox prefilter, an inner join that keeps the highest-risk
  match per building, then a LEFT JOIN back by id.
- Leave every other column as it is.

Record in the header: FEMA's any-part rule and why (water reaching
one corner floods the building); that flood_band_nsi is kept to show
how point data underrepresents the structures in each zone; that
unmatched buildings get an outline band; and that huc12_summary and
huc12_occupancy still count NSI points, so building-level and
subbasin totals differ.

Dev first. In the diff, show:
- the grain check (440,932) and that no other column changed apart
  from the rename;
- a cross-tab of flood_band against flood_band_nsi for matched
  buildings, with counts and total val_struct;
- the underrepresentation: matched buildings in SFHA by outline but
  not by points, and the same for the 500-year (SFHA plus 0.2 PCT),
  with their count, val_struct, and night and day population;
- unmatched buildings by flood_band;
- 3 examples of matched buildings in SFHA by outline but outside by
  points;
- sensitivity to positional error: for buildings in SFHA by outline,
  how many still intersect SFHA when the outline is shrunk inward by
  1 m, 2 m and 3 m (negative buffer in measure_crs, EPSG:5070); the
  same for the 500-year (SFHA plus 0.2 PCT). Use this only to report
  counts; don't add columns for it yet;
- the run time.
```

After reading the diff I said:

```
Promote. Add to the header one line on sensitivity: shrinking each
outline inward by 1 m (EPSG:5070) still leaves 96.1% of SFHA
buildings and 97.3% of 500-year buildings touching the zone, so about
4% depend on a marginal touch. Then run ./transform.sh once, show me
the grain check, drop lake.dev_buildings, and commit and push with
the message "Buildings: flood band from the outline (FEMA any-part
rule), point band kept for comparison".
```

**Should happen:** the agent used `lake.dev_buildings`, so the real table and
transform did not change until I promoted. Dev build 11.5 s; the 1 m sensitivity
test took 2 min 18 s and ran in memory. At the time: grain 440,932 = 440,932; no
other column changed (row-by-row compare, geometry included); among 327,474
matched buildings, 15,034 were in the SFHA by outline against 12,393 by points;
points missed 2,664 buildings that the outline puts in the SFHA ($4.51 billion,
12,719 people at night, 24,954 by day) and 3,014 that the outline puts in the
500-year (SFHA plus 0.2 PCT) and the points put outside both; and shrinking each
outline 1 m inward still left 96.1% of SFHA buildings and 97.3% of 500-year
buildings touching the zone. After "promote", `./transform.sh` rebuilt only
`lake.buildings` (snapshot 99), `dev_buildings` was dropped, and the commit is
`13fc903`.

**Adaptation:** my first sensitivity run showed 100% at every step in the
500-year column. That was a bug in the agent's counter, fixed before the table
above was written. The agent also changed my wording slightly: 97.3% leaves
2.7%, not 4%, so the header says about 4% of SFHA buildings and 3% of 500-year
buildings depend on a marginal touch.

## Prompt 20 — Buildings in the web export

```
1. Add a buildings layer to the web export:
   - configs/_web.yaml: source lake.buildings, all rows; columns id,
     class, matched, n_nsi, use_type, occ_codes, main_occtype,
     flood_band, flood_band_nsi, val_struct and val_cont (rounded),
     pop2amu65, pop2amo65, pop2pmu65, pop2pmo65. PMTiles, layer
     buildings.
   - cards/10-card-pmtiles.md: a buildings section: zoom 13-14, every
     building kept at zoom 14, no drop flags (the Providence test
     build fit without them), 50 MB target. Use the same documented
     sub-pixel rule as flood zones if any building is missing at zoom
     14.
   - The script's card settings to match.
   Show me the diff and wait for my word.

2. Then run /10-export-web-layers buildings and show me the report.
   Don't commit the tiles until I've seen it.
```

After reading the diff I said:

```
Go ahead with part 2. Also update the examples in
.claude/skills/10-export-web-layers/SKILL.md to include the buildings
layer and its row count. Show me the report, including how the
matched column came through, and don't commit anything until I've
seen it.
```

**Should happen:** part 1 was a diff: a `buildings` entry in
`configs/_web.yaml`, a card section (zoom 13 to 14, no flags, every building
kept at zoom 14, 50 MB target, the same sub-pixel rule as the flood zones) and
matching script settings; the agent chose a ceiling of 100 allowed misses, as
for the flood zones, and said so. Part 2 ran `/10-export-web-layers buildings`:
440,932 = 440,932 rows; 440,930 features at zoom 14 plus 2 `ALLOWED` misses
(0.95 m² and 0.64 m², no structure inside); 48.31 MB (50,658,074 bytes), under
the 50 MB target with 2.1 MB to spare. The `matched` column came through as a
real boolean (`true` and `false`, not strings), the numbers as numbers, and
tippecanoe leaves out NULL values, so the map has to treat a missing field as
empty. Tippecanoe printed twelve tile-size messages: six dense zoom-13 tiles in
Providence went over 500 KB, up to 898 KB, and had their coordinate detail
reduced until they fit (no feature lost, but coarser outlines). The card's
estimate had been about 20 MB.

## Prompt 21 — Trim the columns

```
Option 2: trim the buildings layer. Remove id, main_occtype and
val_cont from its entry in configs/_web.yaml (they stay in
lake.buildings). Rebuild with /10-export-web-layers buildings and
show me the report: size, and whether any zoom-13 tile still goes
over 500 KB. Correct the card's buildings section with the real
numbers from this build (size, largest tile, any coarsened tiles)
instead of the Providence estimate. Don't commit until I've seen it.
```

Then I said:

```
Commit and push in two commits:
1. configs/_web.yaml, cards/10-card-pmtiles.md,
   scripts/10_export_web.sh and the skill, with the message "Web
   export: buildings layer".
2. web/data/buildings.pmtiles, with the message "Web layers:
   buildings".
```

**Should happen:** `id`, `main_occtype` and `val_cont` came out of the layer's
entry (they stay in `lake.buildings`), and the layer was rebuilt: 21.48 MB
(22,519,352 bytes) against 48.31 MB, a 56% saving, with the largest zoom-13 tile
at 378,571 bytes and the largest zoom-14 tile at 141,922, and no tile over 500
KB, so no message and no coarsening. The card's buildings section was rewritten
with the real numbers and the reason the three columns are out. The agent named
the cost: a clicked building can no longer be traced back to the lake by its ID,
and the popup shows `occ_codes` and `use_type`, not one occupancy type. Two
commits: `ba7f6c8` (config, card, script, skill) and `e447fe7` (the tiles).

## Prompt 22 — Buildings on the map

```
Add the buildings layer to the map (web/data/buildings.pmtiles, layer
buildings). Keep the settings in config.js.

1. Draw buildings from zoom 13, filled by flood_band (from the
   building outline): dark red for 100-year (SFHA), orange for
   additional risk in a 500-year flood, a light tan for matched
   buildings outside both. Buildings with matched = false are grey,
   whatever their band. Use the same red and orange as the NSI
   points.
2. Layer toggle "Buildings (Overture outlines)", on by default, with a
   note "zoom 13 and closer". Keep the "NSI structures (points)"
   toggle as it is, off by default, so the two can be compared.
3. Legend entries for the four building colors.
4. Click a building for a popup:
   - matched: flood band, and if flood_band_nsi differs, a line such
     as "NSI point method: outside" ; use type, occupancy codes,
     number of NSI structures, structure value, night and day
     population (under and over 65);
   - unmatched: "No NSI record", the Overture class if it has one,
     and its flood band.
   Tiles leave out empty values, so treat any missing field as empty.
5. Add the attribution "Overture Maps Foundation, © OpenStreetMap
   contributors".

Restart the test server if needed and tell me the URL. Don't commit
until I've looked.
```

After looking at it I said:

```
Commit and push web/js/config.js, web/js/app.js and
web/css/style.css with the message "Map: buildings layer with outline
flood band".
```

**Should happen:** outlines from zoom 13 filled by the outline `flood_band`:
dark red `#a50f15` (100-year), orange `#f28e1c` (additional risk), light tan
`#e6d6ad` for matched buildings outside both, grey `#a3a3a3` whenever `matched`
is not true. A "Buildings" toggle, on by default, with the note "zoom 13 and
closer", and the "NSI structures (points)" toggle left as it was, off, so the
two can be compared. Four legend rows. A click opens a popup, built from
`config.js`, with missing values skipped; when the outline and point bands
differ it adds a line like "NSI point method: outside". At the time the toggle
read "Buildings (Overture outlines)", and the attribution named Overture.
Checked in headless Chrome: 143 buildings render at zoom 16.5 in the example
area. The agent added a thin dark outline from zoom 14, which I had not asked
for. The commit is `0f6517b`.

---

# Part 5 — The Overture release update

The morning check found the nightly degraded. The pinned Overture release had
been removed from S3, so the pin moved by hand and everything downstream was
rebuilt.

## Prompt 23 — The morning check

```
/04-check-last-night
```

**Should happen:** **last night: DEGRADED (ingest failed for
`overture_buildings`).** The scheduled `nightly-ri` run started on time and all
five tasks completed, but the flow ended failed with `DEGRADED: INGEST PARTIAL:
failed layers: overture_buildings`. The log said Overture release 2026-10-21.0,
the pinned one, was removed from S3, and that the newest is 2026-12-16.0. It was
the second night in a row (the first was Dec 22). Its last good ingest was
2026-12-21, so silver and the lake still held that data. The contract gate had
passed the table: its freshness limit is long (1,680 h, against 1,093 h of age).
The check is read-only, so it stopped there.

## Prompt 24 — Update the pinned release

```
Update the pinned Overture release by hand, step by step:
1. Record the current key numbers by query: silver_overture_buildings
   rows; structures_master matched points, phantoms, and flood_band
   counts (in_aoi, not is_phantom); lake.buildings rows, matched,
   and flood_band counts.
2. Change the release in configs/01_overture_buildings.yaml from
   2026-10-21.0 to 2026-12-16.0 (check that it's still the newest
   with scripts/01_ingest_bronze.sh latest).
3. Run the ingest for overture_buildings only, then optimize, the
   gate, the lake refresh and ./transform.sh, the same way the
   nightly does.
4. Show me the same numbers after, side by side with the before,
   with the differences.
Don't re-export the web layers or commit anything until I've seen
the comparison.
```

**Should happen:** the agent recorded the numbers, confirmed with
`scripts/01_ingest_bronze.sh latest` that 2026-12-16.0 was the newest, changed
the pin, ran the ingest for `overture_buildings` only, then optimize (that layer
only), the gate (all green; Overture volume 634,530, floor 598,000), the lake
refresh (snapshot 102) and `./transform.sh`, which rebuilt all four tables
(snapshots 103 to 106). Before and after, as the agent reported them:

| Metric | Before | After |
|---|---:|---:|
| `silver_overture_buildings` rows | 630,131 | 634,530 |
| In-AOI, non-phantom points | 360,531 | 360,549 |
| In-AOI phantoms | 1,286 | 1,268 |
| `lake.buildings` rows | 440,932 | 443,161 |
| `lake.buildings` matched | 327,474 | 328,908 |

18 former phantoms now match a building, all in the outside band. The agent
warned that the points with a `building_id` rose by 2,345, much more than the
18, because new footprints became the nearest match for points that already had
one, so the building IDs behind that count can change between releases. The web
layers were not re-exported or committed.

## Prompt 25 — Commit the pin, re-export the web layers

```
1. Commit and push configs/01_overture_buildings.yaml with the
   message "Overture: pin release 2026-12-16.0 (2026-10-21.0 removed
   from S3)". Add a line to that config's notes with today's date and
   why the pin changed.
2. Re-export the web layers with /10-export-web-layers: all six, so
   web/data/ matches the lake. Show me each layer's report.
3. If every check passes, commit and push web/data/ with the message
   "Web layers: rebuilt for Overture 2026-12-16.0".
```

**Should happen:** two commits: `21043ae` (the config, with a dated line in its
notes saying why the pin moved) and `8ac9d4c` (the web layers). All six layers
passed: `huc12` 76, `huc12_occupancy` 387, `flood_zones` 7,185 plus 2 `ALLOWED`,
`gauges` 506, `structures` 360,549, and `buildings` 443,159 plus 2 `ALLOWED`
(0.95 m² and 0.64 m²). The agent ran the export twice because its first output
was cut off and missing three reports; the second run changed nothing. It noted
that the Overture release is the layer that will fail the same way when the next
old release is removed.

---

# Part 6 — The Overture gaps and the switch to USA Structures

Measuring how many buildings Overture missed, finding a better source, adding it
by hand (source, silver, contract, lake), and switching `lake.buildings` to it.
The design of the table did not change.

## Prompt 26 — Where Overture misses buildings, read-only

```
Read-only, to measure gaps in Overture's building coverage:
1. For NSI points in lake.structures_master (in_aoi, not is_phantom)
   with no building_id: count them by census tract (the first 11
   digits of cbfips from lake.silver_usace_nsi_structures, joined on
   fd_id), with each tract's total NSI points and the share unmatched.
   Show the 15 tracts with the highest share, and how many tracts have
   more than 25% unmatched.
2. The same summary by HUC12: unmatched count and share.
3. For the unmatched points, their ftprntsrc values with counts.
4. In lake.silver_usace_nsi_structures (in_aoi points): how many have
   a non-empty usastrucid, as a count and share.
Don't create any files.
```

**Should happen:** no files created. Of 360,549 in-AOI, non-phantom NSI points,
8,782 (2.4%) had no `building_id`. 11 of 247 census tracts had more than 25%
unmatched; the worst tract was 72.2% (904 of 1,252 points), and all 11 are in
county 44007. The 11 tracts together hold 12,214 points, 5,867 of them
unmatched. By HUC12, none was over 25% (the highest was 24.97%, with 1,068 of
4,277), and two HUC12s hold 62% of the unmatched points. The unmatched points
came from all three footprint sources (NGA 6,372, Bing 1,810, ORNL 600). 202,175
points have a non-empty `usastrucid`, 56.07% of them. The agent said the gaps
look like places where Overture has no footprint near the point, which it had
not checked.

## Prompt 27 — Does USA Structures cover those areas? A count-only probe

```
Read-only probe, no files: check whether USA Structures covers the
areas where Overture is missing buildings. Use the public feature
service https://services2.arcgis.com/FiaPA4ga0iQKduv3/ArcGIS/rest/services/USA_Structures_View/FeatureServer/0
with count-only queries (returnCountOnly=true), not downloads.
1. For the 3 worst tracts (44007015000, 44007016300, 44007016400):
   using each tract's boundary from lake.silver_census_tracts as the
   query geometry, compare the number of USA Structures, Overture
   buildings (lake.silver_overture_buildings) and NSI points
   (in_aoi, not is_phantom).
2. The same for one well-covered tract for comparison (pick one with
   under 2% unmatched and a similar number of NSI points).
3. Show the feature service's field list, the date or version it
   reports, and its maximum record count per request.
Use as few requests as possible, with a pause between them.
```

**Should happen:** 6 requests with pauses, count-only, nothing downloaded. For
the three worst tracts, USA Structures had 1,363, 1,118 and 963 polygons,
against 181, 172 and 194 Overture buildings and 1,252, 1,003 and 915 NSI points.
The comparison tract, 44007011901, had 1,142, 1,154 and 1,108: all three agree
within about 4%. About the service: 2,000 records per request, last data edit
2026-10-29 (layer edited 2026-11-16), and a description that still says Alaska
while the layer is nationwide. The agent flagged that its counts include
buildings straddling a tract boundary and that USA Structures may include
outbuildings.

## Prompt 28 — Add USA Structures as a source, by hand

```
/01-add-a-pipeline

Add USA Structures as a new source, run by hand (not in the nightly).
Read configs/13_usgs_wbd_huc12.yaml first; it pages an ArcGIS REST
service the same way, so match its method and style.

- Config: configs/16_usa_structures.yaml.
- Source: https://services2.arcgis.com/FiaPA4ga0iQKduv3/ArcGIS/rest/services/USA_Structures_View/FeatureServer/0
- Filter on the server by state using the {state_fips} token from
  configs/_aoi.yaml (check the STATE_FIPS field's type and format
  first), so it works for any area of interest.
- Keep every field in bronze. Note in the config that the address
  fields (PROP_ADDR, PROP_CITY, PROP_ZIP) must never be exported to
  the web.
- Be polite to the server: the service's 2,000-record page size and a
  short pause between pages.
- Notes: source and agency (FEMA and Oak Ridge National Laboratory),
  structures over 450 sq ft, the service's last data edit date, and
  that the downloadable state geodatabases are older (2023).

Show me the config, then run the ingest for this layer only and
report the row count, the file size, the geometry type and how long
it took. Then commit and push the config (not the data) with the
message "Source: USA Structures (FEMA/ORNL), by hand".
```

The agent showed the config and said the script needed a new method. I said:

```
Approved, with these edits:
1. Save the config as shown, with the note changed to "structures
   over 450 sq ft, per FEMA's description".
2. Add the land_arcgis_paged method as you described, but page by
   OBJECTID ranges (where ... AND OBJECTID > last id, ordered by
   OBJECTID) rather than by offset, and give each request the same
   curl retry and --max-time cap as the other downloads. Show me the
   diff before running.
3. Then run scripts/01_ingest_bronze.sh usa_structures and report
   rows, size, geometry type and time, and record them in the config
   notes.
4. Commit and push the config and the script together with the
   message "Source: USA Structures (FEMA/ORNL), by hand, with a paged
   ArcGIS method".
```

Then I said:

```
Go, with the 300-second cap. After the run, confirm the temp pages
in data/_tmp/ were removed.
```

**Should happen:** the agent checked that `STATE_FIPS` is text, zero-padded
(`"44"`), that the service reports 397,288 structures for the state, and that it
stores Web Mercator (`outSR=4326` has the server reproject). It showed
`configs/16_usa_structures.yaml` and explained that the existing ArcGIS method
cannot do this: it requires a bounding box, hard-codes `where=1=1`, and leaves
paging to GDAL, which has no pause. I approved a new `land_arcgis_paged` method
with edits: page by OBJECTID ranges instead of offset, the same curl retry and
time cap as the other downloads. It checks the landed count against
`returnCountOnly` and replaces bronze only on a match. Run with a 300 s cap per
request: 397,288 rows, 75,550,506 bytes, Multi Polygon, EPSG:4326, 1,004 s
(about 17 minutes), 199 requests 2 s apart; the 199 temp pages were removed. The
config notes say the address fields (`PROP_ADDR`, `PROP_CITY`, `PROP_ZIP`) must
never be exported to the web. Committed as `0399ae6`.

**Adaptation:** the skill never edits scripts, so the agent stopped at the
script change and waited for my approval. The 450 sq ft figure is mine, and the
agent said it had not verified it, so the note says "structures over 450 sq ft,
per FEMA's description".

## Prompt 29 — Silver for USA Structures

```
/02-write-optimal-geoparquet usa_structures

Bronze is data/bronze/bronze_usa_structures.parquet (EPSG:4326,
MultiPolygon, 397,288 rows). Follow the skill: restate, wait for my
OK, build, verify. It's a polygon layer, so the repair applies; no
same-ID merge. This layer is by hand, so don't add it to optimize.sh;
note in the config how to rebuild silver by hand, as the NSI config
does.
```

The agent restated the plan. I said:

```
Yes, proceed. First show me the min and max x and y of the bronze
geometry, to confirm the coordinates are in degrees (EPSG:4326).
```

After the silver was built I said:

```
1. Show me the min and max x and y of the silver geometry, to confirm
   it's in degrees (EPSG:4326).
2. Commit and push configs/16_usa_structures.yaml with the message
   "USA Structures: silver notes".
```

**Should happen:** bronze is EPSG:4326 and so is `silver_crs`, so no transform.
38 columns, 2 invalid polygons repaired, every row a MULTIPOLYGON, and the
float32 `geometry_bbox` checked against the geometry (0 of 397,288 rows fell
short) and renamed to `bbox`. Silver: 397,288 rows, 71,095,171 bytes against
75,550,506 in bronze, a 0.1° window query returning 8,034 rows in 0.034 s
against 0.073 s, 0 invalid and 0 empty. Silver extent in degrees: x -71.862 to
-71.121, y 41.149 to 42.019. The layer stays out of `optimize.sh`'s nightly
list; the by-hand rebuild is recorded in the config notes. Committed as
`c7bb12e`.

**Adaptation:** the first window query ran with an empty window, because `west:`
appears twice in `configs/_aoi.yaml` (the padded box too), so the first timings
meant nothing; the agent recomputed the window as
`scripts/02_optimize_silver.sh` does and reran. It also corrected its own field
count in the notes from 35 to 36.

## Prompt 30 — The contract

```
/05-write-a-contract silver_usa_structures
```

The agent showed the contract. I said:

```
Approve, with one change: add UUID, BUILD_ID and OCC_CLS to the
required columns (check their types with DESCRIBE), keeping OBJECTID.
Save it, run the gate once, and show me the result. If it passes,
commit and push with the message "Contract: silver_usa_structures".
```

**Should happen:** required columns `geometry`, `bbox`, `OBJECTID`, `UUID`,
`BUILD_ID` and `OCC_CLS` (types from a fresh `DESCRIBE`), a row floor of 317,800
(80% of 397,288, the skill's rule of thumb), freshness 8,760 h because the layer
is by hand, and quarantine. The gate passed all 11 checks for the table on its
first run and ended with "gate: all contracts green"; nothing was quarantined.
Committed as `af5a056`. The nightly gate reads every file in `contracts/`, so it
now checks this table too.

## Prompt 31 — Register it in the lake

```
/03-refresh-a-table silver_usa_structures

This is a new table. Check how silver_usace_nsi_structures was first
registered (configs/_lake.yaml, scripts/03_build_datalake.sh,
refresh_lake.sh) and do the same: register it by hand, and keep it
out of the nightly refresh list, as NSI is. Restate the plan and wait
for my OK. After the refresh, show me the snapshot, the row count in
the lake (397,288), and confirm refresh_lake.sh doesn't list it. Then
commit and push any config or script change with the message "Lake:
register silver_usa_structures".
```

The agent restated the plan. I said:

```
OK, proceed. Add the comment to the headers of both refresh_lake.sh
and optimize.sh (comments only, next to the NSI ones), and commit
both files with the message "Lake: register silver_usa_structures".
```

**Should happen:** the NSI table was registered by `scripts/03_build_datalake.sh
refresh`, with no table list and only a comment in the `refresh_lake.sh` header.
The same command created `lake.silver_usa_structures` as snapshot 107, with
397,288 rows, and recorded its checksum. The agent added a comment line to the
headers of `refresh_lake.sh` and `optimize.sh`, next to the NSI lines, so
neither the nightly refresh nor the nightly optimize touches it. Committed as
`fcc2bac`.

**Adaptation:** the agent's check that the new table is absent at snapshot 106
was weak, because it queried the table list as it is now. It said so.

## Prompt 32 — The ID link and the location link, read-only

```
Read-only facts, no files:

1. The ID link: show a few values of NSI usastrucid
   (lake.silver_usace_nsi_structures) next to a few UUID and BUILD_ID
   values from lake.silver_usa_structures, then count how many in_aoi,
   non-phantom NSI points with a non-empty usastrucid match a UUID,
   and how many match a BUILD_ID.

2. The location link, for in_aoi, non-phantom NSI points:
   - inside a USA Structures polygon;
   - not inside, but one within 20 m (measure_crs, EPSG:5070);
   - none within 20 m.
   Where a point has both an ID match and a location match, how often
   are they the same building?

3. USA Structures buildings in the AOI counties: the total; how many
   would have at least one NSI point (using the better link), how many
   none, and how many 2 or more (with the largest). Also the
   distributions of OUTBLDG and OCC_CLS for the ones with no NSI point.

4. The gap check: for the 11 tracts where Overture missed over 25% of
   NSI points, the share of points with no USA Structures building
   under the same link.
```

**Should happen:** no files created. The NSI `usastrucid` is always digits; it
never matches a USA Structures `UUID`, and matches a `BUILD_ID` for 46,507 of
360,549 points (12.9%). By location, in `measure_crs`: 324,753 points inside a
building (90.07%), 32,292 not inside but within 20 m (8.96%), and 3,504 with no
building within 20 m (0.97%), so 357,045 (99.0%) have one. Where both links
exist, 46,485 of 46,499 (99.97%) point to the same building. So the ID is right
where it exists and the location link covers nearly everything. 333,566
buildings would have at least one NSI point and 63,722 none (OUTBLDG is empty in
all of them, so no outbuilding filter is possible); 17,404 would have two or
more (the most is 47). In the 11 worst Overture tracts, only 125 of 12,214
points (1.0%) have no USA Structures building.

## Prompt 33 — Switch the buildings table to USA Structures

```
/07-dev-sandbox

Switch lake.buildings from Overture to USA Structures
(lake.silver_usa_structures). transform/10_structures_master.sql
doesn't change; this only changes transform/40_buildings.sql.

- Grain: one row per USA Structures building in the AOI counties
  (grain key: BUILD_ID).
- NSI link by location, in measure_crs (EPSG:5070): each in_aoi,
  non-phantom NSI point goes to the building it falls inside, else
  the nearest within 20 m; ties to the lowest BUILD_ID; no building
  within 20 m leaves the point unlinked (it stays on the NSI points
  layer).
- Same combining rules and columns as now, except: build_id replaces
  id, and occ_cls (USA Structures OCC_CLS) replaces class. Outline
  flood_band (FEMA any-part rule) and flood_band_nsi as now.

Record in the header: why USA Structures (Overture missed up to 72% of
buildings in some tracts; USA Structures covers 99% of NSI points
within 20 m), why location and not usastrucid (the ID matches only
13% of points, but agrees with location 99.97% of the time, which
supports the location link), and that OUTBLDG is empty, so no
outbuilding filter.

Dev first. In the diff, show:
- the grain check (397,288 = distinct build_id);
- matched and unmatched buildings, and NSI points linked and
  unlinked;
- buildings by flood_band and flood_band_nsi (cross-tab for matched),
  with total val_struct, next to the current Overture-based numbers;
- the underrepresentation by points, as before;
- the 1 m sensitivity test for SFHA and the 500-year;
- phantom NSI points (in_aoi, is_phantom) that have a USA Structures
  building within 20 m: count and 3 examples;
- the run time.
```

After reading the diff I said:

```
Before promoting:
1. Redo the 1 m sensitivity for the 500-year as SFHA plus 0.2 PCT
   (34,369 buildings in dev), and use that in the header.
2. Read-only: the distribution of IMAGE_DATE (by year) and PROD_DATE
   in lake.silver_usa_structures. Record the imagery years in the
   header and in configs/16_usa_structures.yaml notes, beside NSI's
   2026 release.
Then promote: run ./transform.sh once, show the grain check, drop
lake.dev_buildings, and commit and push with the message "Buildings:
switch to USA Structures (FEMA/ORNL), linked to NSI by location".

Then fix the three files that refer to the old columns
(configs/_web.yaml: class to occ_cls; scripts/10_export_web.sh: the
id column to build_id; web/js/config.js: "Overture class" to the
USA Structures occupancy class, and the attribution: USA Structures
(FEMA/ORNL) instead of Overture for buildings). Show me the diff and
wait for my word.
```

**Should happen:** the agent built `lake.dev_buildings` (9.4 s) and compared it
with the real table. Grain 397,288 = 397,288 distinct `build_id`, the same as
the FIPS rule and as intersecting the county polygons. 16 columns, with
`build_id` and `occ_cls` in place of `id` and `class`. Matched 333,566
(Overture: 328,908), NSI points linked 357,045 (351,767), unlinked 3,504
(8,782). The 1 m sensitivity: 96.5% of SFHA buildings and 98.0% of 500-year
buildings still touch the zone. 287 of the 1,268 in-AOI phantoms have a USA
Structures building within 20 m; they stay phantoms, because
`transform/10_structures_master.sql` does not change here. After "promote",
`./transform.sh` rebuilt only `lake.buildings` (snapshot 109), the dev table was
dropped, and the commit is `af1c85a`. The footprints' imagery dates (2025 for
79.2%, 2011 for 12.1%) are in the header and the config notes.

**Adaptation:** the agent's first 500-year sensitivity (14,989 of 15,418, 97.2%)
counted only the 0.2 PCT buildings, so it did not match the old header's
definition, which is the SFHA and the 0.2 PCT band together. I had it redo the
measure that way before promoting: 33,679 of 34,369 (98.0%). The agent also
corrected an old header figure: 73.9% of buildings with two or more points have
more than one occupancy code (12,859 of 17,404), not 75%.

## Prompt 34 — Fix the files that name the old columns, and rebuild the tiles

```
Before committing:
1. In web/js/config.js, remove "© OpenStreetMap contributors" from the
   data attribution (the basemap credits OpenStreetMap itself).
2. In configs/16_usa_structures.yaml, note that the NSI points are the
   2026 release, confirmed by fields that exist only in that release
   (resunits, zone_sub, static_bfe).
3. Update the buildings count in configs/_web.yaml notes to 397,288,
   and change id to build_id in
   .claude/skills/10-export-web-layers/SKILL.md.
Then commit and push all of these files together with the message
"Web export and map: buildings from USA Structures".

Then re-export only the buildings layer with /10-export-web-layers
buildings and show me the report. Don't commit the tiles until I've
seen it.
```

**Should happen:** in `configs/_web.yaml` `class` became `occ_cls`; in the
script the ID column became `build_id`; in `web/js/config.js` the popup says the
USA Structures occupancy class and the attribution names USA Structures
(FEMA/ORNL). I also had the agent remove "© OpenStreetMap contributors" from the
data attribution, because the basemap credits OpenStreetMap itself, and record
in the USA Structures config that the NSI points are the 2026 release, confirmed
by fields that exist only in that release (`resunits`, `zone_sub`,
`static_bfe`). One commit, `19391aa`. Then `/10-export-web-layers buildings`:
397,288 = 397,288 rows and features at zoom 14, 20.24 MB (21,223,897 bytes), and
**no** `ALLOWED` misses, because every USA Structures building drew at zoom 14.
The tiles were not committed yet.

## Prompt 35 — The skill's count, and the tiles

```
1. Update the buildings count on line 20 of
   .claude/skills/10-export-web-layers/SKILL.md to 397,288, and commit
   and push it with the message "Skill: buildings count".
2. Commit and push web/data/buildings.pmtiles with the message "Web
   layers: buildings from USA Structures".
```

**Should happen:** `22f4085` updated the buildings count in the skill's worked
example to 397,288, and `bfa9c32` committed `web/data/buildings.pmtiles`.

## Prompt 36 — Checks on the NSI data, and a docs paragraph

```
Read-only checks on NSI population and value, no files:
1. Population: for in_aoi points, total night population (2 AM) and
   the 65+ share, by county (first 5 digits of cbfips) and for the
   whole AOI. Compare the AOI total with Rhode Island's 2020 Census
   population (1,097,379).
2. Structure value: for RES1 (single-family), the median and the 10th
   and 90th percentile of val_struct, and of val_struct per sqft (NSI
   sqft), overall and by med_yr_blt decade.
3. Size check: for RES1 points linked to a USA Structures building,
   compare NSI sqft with the building's SQFEET times num_story: the
   median ratio, and the share within 25%.
4. Population per home: for RES1, the median and spread of total
   night population per structure.
```

After reading the results I said:

```
Add a short "Checks on the NSI data" paragraph to the "Limits of the
data" section of 08_spatial_joins/README.md (aggregate figures only,
no individual buildings):
- NSI night population for the AOI is 1,136,234, within 3.5% of the
  2020 Census (1,097,379); 17.9% aged 65 and over, ranging from 15.7%
  to 24.3% by county.
- Population is assigned to buildings from census-block totals, so a
  single building's numbers are an average, not its real occupants.
- Single-family structure values: median $260,701 ($176 per sq ft), as
  depreciated replacement cost without land, so well below sale
  prices.
- NSI square footage is a median 31% smaller than USA Structures
  footprint times stories, so structure values are more likely low
  than high, consistent with Sanderson and Cox (2023).
Commit and push with the message "Docs: checks on the NSI data".
```

**Should happen:** the first prompt was read-only. For the AOI the NSI night
population is 1,136,234, 3.5% above the 2020 Census count of 1,097,379; 17.9% is
65 and over, from 15.7% to 24.3% by county; the median single-family structure
value is $260,701 ($176 per sq ft); NSI square footage is a median 31% smaller
than the footprint times stories. The second prompt added them to "Limits of the
data" in `08_spatial_joins/README.md`, as aggregates only, and committed
`c8480f9`. The agent said it had not checked the sentence about census-block
totals or the consistency with Sanderson and Cox against their sources; those
were my words.

---

# Part 7 — Map version 1, part 2: the panel, the ranked list, the popups, the About dialog

Everything the map shows when you click or ask. All text stays in `config.js`.

## Prompt 37 — The subbasin panel

```
Map version 1, part 2. Keep all labels and text in config.js.

1. Click a subbasin: a side panel (in the controls column on desktop,
   a bottom sheet on a phone) showing its name and HUC12 code, area,
   stream and coastal gauge counts, a small table of the four bands
   (100-year, additional risk, 500-year, outside) with structures,
   structure value, night and day population, and the vulnerable
   occupancy breakdown for the selected band from
   web/data/huc12_occupancy.json: EDU1, RES6, COM6, RES5, RES2, GOV2,
   with structures and day and night population by age. Mark a
   subbasin with structures in the band and no stream gauge.
```

**Should happen:** clicking a subbasin opens a panel (in the controls column on
a desktop, a bottom sheet on a phone) with its name and HUC12 code, area (sq mi,
then sq km), stream and coastal gauge counts, the four-band table, and the
vulnerable occupancies for the selected band from `huc12_occupancy.json`. A
subbasin with structures in the band and no stream gauge gets a dashed-border
note, and the map outlines it. The chosen subbasin is outlined in black; the ×
button and Escape close the panel. The agent added band buttons in the table
(each band name switches the map's band), which I had not asked for. It named a
limit: selection was by click or tap only. Nothing committed.

## Prompt 38 — The ranked list, the popups and the About dialog

```
You've done item 1. Please also do items 2, 3 and 4 from my last
prompt: the ranked list (also usable by keyboard, so it doubles as a
way to pick a subbasin without the map), the gauge and NSI point
popups, and the About panel. Then start the test server, tell me the
URL, and don't commit until I've looked at all four.
```

**Should happen:** I had pasted only item 1 the first time, so the agent had
built item 1 only; this asked for the rest. The ranked list ("Rank subbasins")
sits above the controls; each row is a button, so Tab and Enter pick a subbasin
with no map needed, and a hidden status line announces the choice. The gauge
popup (name, type, USGS site number, drainage area) and the NSI point popup
(occupancy type, flood band, FEMA zone, subbasin, value, population by age) open
on a real click, in the order gauge, NSI point, building; the agent tested them.
The About dialog is a native modal: Escape, the × button and a click on the
backdrop close it, and focus returns to the button.

**Adaptation:** the agent said plainly that it had built items 2 to 4 from my
one-line description of them, so I should check the wording. It also said it
wrote the About text from what the session had established, and that the line
about the layers being exported by hand, so they can lag the sources, was the
one to check first.

## Prompt 39 — What was missing: the gauge link and the About text

```
Some of items 2-4 were missing from what you had. Please check and add:
1. Gauge popup: a link to its USGS monitoring-location page, built
   from the ID (https://waterdata.usgs.gov/monitoring-location/ plus
   the site number); confirm the drainage-area unit against the USGS
   field description if you can.
2. About: make sure it covers
   - how to read the map: the four bands, the shared color scale for
     the three flood views, the gauge-gap outline, and buildings
     (flood band by outline, FEMA's any-part rule) versus NSI points;
   - data sources with their vintages (NSI 2026 release, USA
     Structures imagery mostly 2025, FEMA NFHL, USGS gauges and WBD);
   - a short summary of the limits, with a link to "Limits of the
     data" in 08_spatial_joins/README.md on GitHub (use the repo's
     remote URL);
   - credits, including Matt Forrest's SpatialLab, and a line that the
     pipeline was built with Claude Code as an AI assistant;
   - that the code works for any area of interest, with Rhode Island
     as the worked example.
Show me the About text in full before committing.
```

**Should happen:** the gauge popup now ends with a link to its USGS
monitoring-location page, built from the site number. `curl` got a 403 from that
address, which looks like USGS blocking scripted requests; the agent had not
confirmed the link opens in a browser. The agent could not confirm the
drainage-area unit: the USGS schema page lists `drainage_area` with no unit, and
only `contributing_drainage_area` says square miles, so "sq mi" stays by USGS
convention, and `config.js` says so. It found no vintage for the FEMA flood
layer, the gauges or the watershed boundaries (the pipeline records none), so
the text says "as published or served when last pulled". The USA Structures
figure comes from the imagery years in the source config. The agent showed the
About text in full before committing.

## Prompt 40 — Edits to the About text, then commit

```
Small edits to the About text, then commit:
1. Credits: start with "By Pamela Green." Change the AI line to
   "Built by Pamela Green with an AI coding assistant." Replace the SpatialLab line with "Pipeline techniques
   learned while working through the exercises in Matt Forrest's
   SpatialLab (Modern GIS) course; skills taken from it are credited
   in the repo." Keep the SpatialLab link.
2. Buildings and NSI points: "NSI points mark one spot for each
   structure, usually inside its building."
3. Data and vintages: replace "The source data refreshes nightly" with
   "Some sources refresh nightly and others by hand (NSI, USA
   Structures, WBD), and these web layers are exported by hand, so
   they can be older than the sources."
Then commit and push web/index.html, web/css/style.css, web/js/app.js
and web/js/config.js with the message "Map: subbasin panel, ranked
list, gauge and NSI popups, About".
```

Then I said:

```
In the About credits, change the AI line to exactly "Built by Pamela
Green with Claude Code (Anthropic) as an AI coding assistant." Commit
and push with the message "Map: name the AI assistant in About".
```

**Should happen:** the credits start with the author line, the SpatialLab line
says the pipeline techniques were learned while working through the course
exercises and that skills taken from it are credited in the repo, and the
NSI-points and data sentences were reworded. One commit, `5e6ea95`, with
`web/index.html`, `web/css/style.css`, `web/js/app.js` and `web/js/config.js`.
The agent did not rerun the browser test after the text edits, which changed
only strings. The next prompt changed the AI line to name the tool, committed as
`e0a3e43`.

---

# Part 8 — Publishing with GitHub Actions

The map is a folder of static files, so GitHub Pages can serve it. There is no
server to run.

## Prompt 41 — Publish to GitHub Pages

```
Stop the test server. Then create .github/workflows/pages.yml to
publish the web/ folder to GitHub Pages with GitHub Actions:
- runs on a push to main that changes anything under web/, and can
  also be started by hand (workflow_dispatch);
- permissions: contents read, pages write, id-token write;
- steps: checkout, configure-pages, upload-pages-artifact with path
  web, deploy-pages; use the current major versions of the official
  actions;
- one deployment at a time (a concurrency group).
Show me the file, then commit and push it with the message
"Publish the map to GitHub Pages".
```

**Should happen:** `.github/workflows/pages.yml`: it runs on a push to `main`
that changes anything under `web/` and by hand (`workflow_dispatch`), with
permissions contents read, pages write and id-token write. The steps are
checkout (v7), configure-pages (v6), upload-pages-artifact (v5) with `path:
web`, and deploy-pages (v5), the latest releases `gh` reported. The concurrency
group is `pages`, with `cancel-in-progress: false`, so a newer run waits for the
one in progress. The agent stopped the test server first, parsed the YAML, and
committed `1ef8fe4`. It said what the push alone would not do: the workflow file
is under `.github/`, not `web/`, so it does not start a deployment, and Pages
must be set to "GitHub Actions" in the repository settings first. Pages is set
that way now, and the workflow's runs show success.

---

# Part 9 — The AOI outline and the shoreline-clipped Census counties

An outline of the area of interest as a layer of its own, first from the
TIGER/Line counties, which ran out over open water, then from the Census
cartographic boundary counties, which follow the coast.

## Prompt 42 — The AOI outline, the outline styling and smaller gauges

```
/07-add-a-transform

transform/50_aoi_outline.sql, table lake.aoi_outline: one row, the
union of the AOI county polygons from lake.silver_tiger_counties
(county_fips copied by hand from configs/_aoi.yaml, as in
40_buildings; say so in the header). Columns: name (from
configs/_aoi.yaml name), geometry. Grain check: 1 row. Run
./transform.sh and commit and push with the message "Transform: AOI
outline".

Then add it to the web export: an aoi_outline entry in
configs/_web.yaml (columns name), a card section (zoom 6-14, keep all
detail, 1 MB target), the script settings to match; run
/10-export-web-layers aoi_outline and show the report.

Then the map, keeping settings in config.js:
- AOI outline: a dark line (about 2.5 px, zooming up to 3.5 px) above
  the subbasins and flood zones, below the labels; always on; a legend
  entry "Area of interest (Rhode Island)".
- Subbasin outlines: a white casing (about 2 px) under a thin dark
  grey line (about 0.7 px), so they show on light and dark fills.
- Gauges: smaller when zoomed out (radius growing with zoom, about
  3 px at zoom 8 up to 7 px at zoom 13), drawn below the basemap
  labels so town names stay readable.
Restart the test server, tell me the URL, and don't commit the map or
the tiles until I've looked.
```

**Should happen:** `transform/50_aoi_outline.sql` (the county codes and the name
copied by hand from `configs/_aoi.yaml`, as in `40_buildings.sql`), built by
`./transform.sh` as snapshot 111, with 1 row and 1 key, and committed as
`aa4d61e`. The second run skipped it as unchanged. Then the export: an
`aoi_outline` entry in the config, a card section (zoom 6 to 14,
`--no-line-simplification --no-tiny-polygon-reduction`, 1 MB target) and script
settings; the report was 1 = 1 rows, 1 = 1 features at zoom 14, 0.07 MB (72,443
bytes). On the map: a dark line from 2.5 px at zoom 6 to 3.5 px at zoom 14,
always on, above the subbasins and flood zones and below the labels, with the
legend entry "Area of interest (Rhode Island)"; subbasin outlines as a 2 px
white casing under a 0.7 px dark grey line; gauges from about 3 px at zoom 8 to
7 px at zoom 13, under the basemap labels. The agent flagged what it saw: the
outline follows the TIGER county polygons, which include coastal water, so it
ran well out into Block Island Sound and the bay and was not a shoreline. It
also noticed the card still said 440,932 buildings. Nothing in `web/` was
committed.

## Prompt 43 — Commit the map and the outline tiles

```
Update the buildings count in cards/10-card-pmtiles.md to 397,288.
Then commit and push configs/_web.yaml, cards/10-card-pmtiles.md,
scripts/10_export_web.sh and web/js/config.js (and any other changed
web file) with the message "Map: AOI outline, subbasin outline
casing, smaller gauges", and web/data/aoi_outline.pmtiles with the
message "Web layers: AOI outline".
```

**Should happen:** two commits: `64dee4a` (config, card, script and the three
web files) and `962d449` (`web/data/aoi_outline.pmtiles`, 72,443 bytes). The
agent changed the buildings count in two places in the card and left two
Overture-era passages in the buildings section alone, because their numbers
needed re-measuring on the new tiles. That is the next prompt.

## Prompt 44 — The card's buildings section

```
Update the Building outlines section of cards/10-card-pmtiles.md to
the USA Structures build: 397,288 buildings, all present at zoom 14,
no allowed misses, 20.24 MB (21,223,897 bytes). Keep the note on why
id, main_occtype and val_cont were left out, but date the Overture
measurements as earlier history or remove them. Commit and push with
the message "Card: buildings section for USA Structures". Then stop
the test server.
```

**Should happen:** the section now describes the USA Structures build (397,288
buildings, all present at zoom 14, no allowed misses, 20.24 MB) and keeps the
reason the three columns were left out. The 48.31 MB build and the two sliver
buildings are labelled "the earlier Overture build". The agent dropped the old
tile-by-tile statistics, because they described the Overture tiles. Committed as
`7862858`. The test server was stopped.

## Prompt 45 — The Census cartographic boundary counties, by hand

```
/01-add-a-pipeline

Add the Census Bureau cartographic boundary counties (shoreline-
clipped, 1:500,000) as a new by-hand source. Read
configs/06_tiger_counties.yaml first and match its style.
- Find the newest cb_YYYY_us_county_500k.zip on www2.census.gov
  (GENZ folders) and tell me the year before using it.
- Config: configs/17_census_cb_counties.yaml; keep only the AOI
  counties, using the {state_fips} and {county_fips} tokens from
  configs/_aoi.yaml, so it works for any area of interest.
- Notes: what cartographic boundary files are (clipped to the
  shoreline, generalized, for display, not for area calculations),
  the vintage, and how to rebuild by hand.
Show me the config and wait for my OK. Then run the ingest and report
rows and geometry type.

Then, one at a time with my OK between each: build silver with
/02-write-optimal-geoparquet; write a contract with
/05-write-a-contract (I'd suggest a row floor of the AOI county count,
long freshness as a by-hand layer); register it in the lake as with
USA Structures. Commit and push each piece as it's done, with a short
message describing it.
```

The agent showed the config and asked about a script line. I said:

```
OK. Change the ALAND and AWATER sentence to: "ALAND and AWATER are the
Census Bureau's official land and water areas (the same values as in
the TIGER/Line file), not measured from these generalized shapes."
Add the script line, save the config, run the ingest and report rows
and geometry type. Then commit and push the config and script with
the message "Source: Census cartographic boundary counties, by hand",
and continue with silver.
```

**Should happen:** the newest file is `GENZ2025/shp/cb_2025_us_county_500k.zip`
(11.76 MB, last modified 2026-04-23); the 2026 folder did not exist yet (404).
The five AOI GEOIDs return 5 features in NAD83 (EPSG:4269). The agent showed
`configs/17_census_cb_counties.yaml`, with notes on what the cartographic
boundary files are, the vintage and how to rebuild by hand, and said the layer
needed one `method_for` line in `scripts/01_ingest_bronze.sh` (same method as
`tiger_counties`) and would stay out of the nightly. The ingest landed 5 rows,
30,568 bytes, native EPSG:4269. Committed as `3557d55`.

**Adaptation:** I dictated that ALAND and AWATER are "the same values as in the
TIGER/Line file". The agent checked that claim before relying on it: the values
differ by under 0.01% for the five counties (only Bristol's ALAND is identical),
so they are the same measure, not the same numbers. The config note says that.

## Prompt 46 — Silver for the counties

```
OK, run it, then commit and push the optimize.sh comment and the
config notes with the message "Census cartographic boundary counties:
silver". Then continue with the contract.
```

**Should happen:** EPSG:4269 to 4326, the float32 `geometry_bbox` dropped and
rebuilt as a 4326 `bbox`, polygon repair applied, Hilbert sort, zstd. The agent
expected "not smaller, not faster" at 5 rows and said so; the layer stays out of
the nightly, with a comment line in `optimize.sh`'s header. Committed as
`777c80a`.

## Prompt 47 — The contract and the lake registration

```
OK. Save it, run the gate, and if it passes, commit and push with the
message "Contract: silver_census_cb_counties". Then register it in the
lake by hand, as with USA Structures (comment lines in the
refresh_lake.sh header only, not in the nightly list), and commit and
push with the message "Lake: register silver_census_cb_counties".
```

**Should happen:** the contract (`contracts/silver_census_cb_counties.yaml`)
asks for the columns `geometry`, `bbox`, `GEOID` and `NAME`, an exact row floor
of 5 (the AOI county count), freshness of 17,520 h (730 days) because it is by
hand and Census publishes yearly, and quarantine; the gate was green (82 PASS, 0
FAIL), committed as `96a49da`. The same command as for USA Structures created
`lake.silver_census_cb_counties` as snapshot 112, with 5 rows and 5 distinct
GEOIDs, and a comment line in the `refresh_lake.sh` header only; committed as
`1d803b2`.

**Adaptation:** I suggested a floor of the county count and long freshness; the
agent chose the violation policy (quarantine, as in every other contract)
because I did not say, and picked 730 days to match the NSI contract.

## Prompt 48 — Switch the outline to the shoreline-clipped counties

```
/07-dev-sandbox

Switch transform/50_aoi_outline.sql to read the shoreline-clipped
counties from lake.silver_census_cb_counties instead of
lake.silver_tiger_counties. Same grain (1 row), same columns. Update
the header: why the cartographic boundary counties (clipped to the
shoreline, so the outline follows the coast instead of crossing open
water), and that they are generalized for display, so the outline is
for drawing only, not for measuring.

Dev first. In the diff, show the grain check, the vertex count and
number of parts against the current outline, and the area of each
(in measure_crs, EPSG:5070), so I can see how much water drops out.

After my "promote": run ./transform.sh, re-export with
/10-export-web-layers aoi_outline, restart the test server and tell
me the URL. Don't commit the tiles until I've looked.
```

I said:

```
Commit and push transform/50_aoi_outline.sql with the message
"AOI outline: shoreline-clipped Census counties", and
web/data/aoi_outline.pmtiles with the message "Web layers: AOI
outline along the shoreline". Then stop the test server.
```

**Should happen:** the agent built `lake.dev_aoi_outline` and compared it with
the real outline:

| | TIGER/Line (before) | Cartographic boundary (after) |
|---|---|---|
| Rows | 1 | 1 |
| Parts | 2 | 14 |
| Vertices | 2,669 | 1,289 |
| Area (EPSG:5070) | 4,001.5 km² | 2,843.4 km² |

so 1,159.2 km² of the old outline lies outside the new one (29% of its area),
the water that drops out, and 1.18 km² of the new outline lies outside the old
one, an effect of generalizing the boundary. The new header says why the
cartographic boundary counties (clipped to the shoreline) and that they are
generalized for display, so the outline is for drawing only. I said "commit"
without saying "promote", and the agent treated that as the promote: it ran
`./transform.sh` (snapshot 114), dropped the dev table, re-exported
`aoi_outline` (1 = 1 rows and features, 0.08 MB), took one headless screenshot,
and committed `4e5e87c` (the transform) and `4a5e65b`
(`web/data/aoi_outline.pmtiles`, 82,448 bytes). Then it stopped the test server.

**Adaptation:** I had asked to look before committing the tiles, and I had not
said "promote". The agent said what it had done and why.

---

# Part 10 — The basemaps: Auto, Light, Streets and Imagery

A basemap choice, with imagery from the USGS after the Esri terms turned out not
to cover this use, and an automatic switch by zoom as the default.

## Prompt 49 — A basemap choice

```
Add a basemap choice to the map, keeping all settings in config.js:
- A "Basemap" control in the controls panel with two options (radio
  buttons): "Map" (the current OpenFreeMap style, the default) and
  "Imagery".
- Imagery: USGS Imagery Only from The National Map as raster tiles
  (https://basemap.nationalmap.gov/arcgis/rest/services/USGSImageryOnly/MapServer/tile/{z}/{y}/{x}),
  with its attribution. Check its maximum zoom and let MapLibre
  overzoom beyond it. Place it above the basemap's land and water
  fills but below its roads and labels, so town names and roads stay
  readable; hide the land and water fills while imagery is shown.
- All data layers stay on top as now. In imagery mode, lower the
  subbasin fill opacity a little so the imagery shows through, and
  check the outlines, buildings and gauges are still easy to see.
- Remember the choice in the URL or local storage.
- Mention the imagery source in the About panel's data section.
Test both options at zoom 9 and zoom 16, restart the test server and
tell me the URL. Don't commit until I've looked.
```

**Should happen:** a "Basemap" group with "Map" and "Imagery" radio buttons
between Metric and Layers; USGS Imagery Only raster tiles above the style's land
and water fills and below its roads and labels, with the fills hidden; subbasin
fill opacity lowered from 0.8 to 0.5 in imagery mode; the choice remembered in
local storage (MapLibre already uses the URL hash for the view); a line in
About. The agent checked the service's maximum zoom: it serves tiles up to zoom
16 (scale 1:9,028), and zoom 17 and 18 return 404, so the setting is `maxzoom:
16` and MapLibre enlarges the zoom 16 tiles beyond it. Tested at zoom 9 and 16
with a real click and a reload. It saw a few blank-looking blocks over open
water at zoom 9, which look like the service's own blank tiles. Nothing
committed.

## Prompt 50 — Esri World Imagery, and the zoom fade

```
Two changes before committing:
1. Replace the USGS imagery with Esri World Imagery
   (https://server.arcgisonline.com/ArcGIS/rest/services/World_Imagery/MapServer/tile/{z}/{y}/{x}),
   with Esri's required attribution. Check Esri's published terms for
   using this service in a public web map and tell me what they
   require; don't commit until I've seen that.
2. Fade the subbasin fill out as you zoom in (full opacity to zoom 12,
   none by zoom 14), in both basemap options, keeping the subbasin
   outlines. Update the About text for the imagery source.
Restart the test server, tell me the URL, and test at zoom 10 and 17.
```

**Should happen:** Esri World Imagery replaced the USGS imagery, and the
subbasin fill fades from full opacity at zoom 12 to none at zoom 14 in every
basemap, with the outlines kept. The agent read the published Esri agreements
(Master Agreement E204, revised 2026-08-14, and the Product-Specific Terms E300,
2026-11-10) and found **no permission** for keyless raw tile use on a public
site: §3.2 allows Esri data only with the products it was provided for, and the
product terms tie basemap use to an ArcGIS Location Platform key. It did not
fetch two Esri pages that returned empty or 404, and it did not read the
third-party data terms. It listed three options: go back to USGS, get a Location
Platform key, or ask Esri. The fade works at zoom 15 and the subbasin can still
be selected by a click where the fill is transparent.

**Adaptation:** I chose the first option in the next prompt. Esri is not in the
map.

## Prompt 51 — An automatic basemap, with Light, Streets and Imagery overrides

```
Replace the basemap choice with an automatic basemap plus an override,
keeping all settings (thresholds, style URLs, labels) in config.js:

- "Auto" (default): the Light style (OpenFreeMap Positron) when zoomed
  out, where the subbasin colors matter, and the Streets style
  (OpenFreeMap Liberty, https://tiles.openfreemap.org/styles/liberty)
  from zoom 13, where buildings appear. Switch without losing the
  view, the selected subbasin or the layer settings, and without a
  visible flash; choose the approach (style switching or one style
  with zoom-based layers) that does this best, and tell me which.
- Override options (radio buttons): Auto, Light, Streets, Imagery.
  Light and Streets stay fixed at every zoom.
- Imagery: the USGS imagery only up to the zoom where it is still
  sharp (find its native maximum zoom from the service and check
  visually; probably about 16). Beyond that, fade the imagery out and
  show Streets underneath, with a small note on the map: "Imagery
  shown up to zoom N; street map beyond".
- Data layers stay on top in every option, and the subbasin fill keeps
  fading out as you zoom in. Check buildings, flood zones and gauges
  are easy to see over Streets at zoom 15 to 17.
- Remember the override in the URL or local storage. Update the About
  text.
Restart the test server, tell me the URL, and don't commit until I've
looked.
```

**Should happen:** the agent chose **one merged style, not style switching**:
OpenFreeMap's Positron (Light) and Liberty (Streets) share one vector source, so
it loads both layer sets into one style and switches their visibility by zoom
range. A `setStyle` would have dropped the data layers and the selected subbasin
and flashed. The data layers sit above all roads and below all labels. Auto
shows Light below zoom 13 and Streets from 13; Light and Streets are fixed at
every zoom. The swap is a hard cut, not a crossfade: a crossfade of vector
layers is not possible, and in the zoom-13 screenshot there was no gap or blank
frame, though the agent had not watched it live. Imagery is the USGS imagery,
fully opaque to zoom 16, fading out by 17 with Streets underneath, and a small
chip on the map reads "Imagery shown up to zoom 16; street map beyond". The
settings (thresholds, style URLs, labels, imagery) are in `config.js`. Tested in
headless Chrome: the default, the layer counts below and above zoom 13, the
subbasin and the flood-zone toggle surviving mode changes, and persistence after
a reload. At zoom 15 to 17 over Streets the buildings, flood zones and gauges
are easy to see.

**Adaptation:** the agent said what it had not done: the phone layout of the
chip and the radios, keyboard use of the radios, and a check of the JavaScript
syntax (`node` is not installed). It also noticed Liberty draws its own
buildings, which blurred with the overlay, and hid them while the overlay was
on, which Prompt 52 generalizes.

## Prompt 52 — Hide the basemap's own buildings

```
When the Building outlines overlay is off, the Streets basemap shows
OpenStreetMap's own buildings, which are patchy (present in some
areas, absent in others), so they look like our data. Hide the
basemap's building layers in every mode, and note why in config.js.
Check at zoom 16 in two areas (one where OpenStreetMap has buildings,
one where it doesn't) that turning the overlay off leaves no buildings
drawn. Restart the test server, tell me the URL, and don't commit
until I've looked.
```

**Should happen:** `hideLayers: ['building', 'building-3d']` in `config.js`,
with a comment saying why: OpenStreetMap's buildings are patchy, so they look
like our data. At zoom 16 with the overlay off, in downtown Providence (27
OpenStreetMap building features in the loaded tiles) and the Block Island
airport area (1), the three basemap building layers (Positron's `building`,
Liberty's `building` and `building-3d`) were hidden in all four modes, and a
query for their rendered features returned 0. The test's name pattern also
caught the overlay's own two layers, which were off. The agent said the Block
Island area is a weak test, since it has few buildings either way, and that it
saved screenshots for Auto and Streets only.

## Prompt 53 — Commit the basemap

```
Commit and push web/index.html, web/css/style.css, web/js/app.js and
web/js/config.js with the message "Map: automatic basemap by zoom,
with Light, Streets and Imagery overrides; hide basemap buildings".
Then stop the test server.
```

**Should happen:** `33267c0`, with `web/index.html`, `web/css/style.css`,
`web/js/app.js` and `web/js/config.js`; the test server was stopped. The Pages
workflow ran and succeeded.

---

## Prompt 54 — Towns instead of subbasins

```
Propose how to add the towns, then: (1) transform 64 gets totals, shares and
rates for the map; (2) export a towns layer (PMTiles, shares to one decimal)
and the not-assigned JSON; (3) change the map to color towns, with a town
panel and ranked list, remove the subbasin colors, panel, ranked list,
gauge-gap outline and gauges from the map, and update the wording and docs.
Serve it locally and wait for my word before anything is pushed.
```

**Should happen:** steps 1 and 2 were committed and pushed ("Transform 64:
totals, shares and rates for the map", "Web export: towns layer"). Step 3 changed
`web/js/config.js`, `web/js/app.js`, `web/index.html` and `web/css/style.css`:
seven measures (four follow the flood band, three do not), three bands, a town
panel, a ranked list with a "Not shown" group, hatching for towns with no value,
and the records not placed in a town in About. `huc12.pmtiles`, `gauges.pmtiles`
and `huc12_occupancy.json` left `web/data/`; their config entries, card sections
and script cases stay. Not committed until the owner had looked at it locally.

---

## Commits

Everything from the card to the map, in order. Commits between the spatial joins
docs (`7db372c`) and the card belong to steps 04 to 08, except `453fb6e`. The
commits from the card on were made and pushed from Claude Code.

| Commit | Message | What |
|---|---|---|
| `453fb6e` | Ingest: continue past a failed layer, retry it later, report DEGRADED | the ingest change that made the nightly report DEGRADED (Prompt 23) |
| `e26f0b5` | Card: tippecanoe settings for the web layers | `cards/10-card-pmtiles.md` |
| `a90a1e8` | Config: web layers | `configs/_web.yaml` |
| `af4a4fd` | Script: export the web layers | `scripts/10_export_web.sh`, tested on `huc12` |
| `59ea12b` | Track web/data; correct number types in the web card and config | `.gitignore` now `/data/`; the DOUBLE and 1 MB notes |
| `371beae` | Skill: export the web layers | `.claude/skills/10-export-web-layers/` |
| `082729c` | Skill: remove credit line | the credit line removed from the skill |
| `62b0795` | Rules: the web export | `rules/02-web.md` and its import in `CLAUDE.md` |
| `7f3f5eb` | Web export: allow sub-pixel flood-zone slivers, listed in the report | the sub-pixel tolerance: script, card, skill |
| `622a57b` | Web layers: first build | the first five files in `web/data/` |
| `738558a` | Map: subbasin choropleth, flood bands, layer toggles | `web/` part 1 and `scripts/serve_web.py` |
| `bdc216f` | Transform: buildings with NSI attributes | `transform/40_buildings.sql`, on Overture outlines |
| `13fc903` | Buildings: flood band from the outline (FEMA any-part rule), point band kept for comparison | the outline flood band, with the point band kept |
| `ba7f6c8` | Web export: buildings layer | the buildings layer in the config, card, script and skill |
| `e447fe7` | Web layers: buildings | `web/data/buildings.pmtiles`, Overture, 21.48 MB |
| `0f6517b` | Map: buildings layer with outline flood band | buildings on the map |
| `21043ae` | Overture: pin release 2026-12-16.0 (2026-10-21.0 removed from S3) | `configs/01_overture_buildings.yaml`, the new pin |
| `8ac9d4c` | Web layers: rebuilt for Overture 2026-12-16.0 | `web/data/`, all six layers rebuilt |
| `0399ae6` | Source: USA Structures (FEMA/ORNL), by hand, with a paged ArcGIS method | `configs/16_usa_structures.yaml` and the `land_arcgis_paged` method |
| `c7bb12e` | USA Structures: silver notes | the silver notes in the same config |
| `af5a056` | Contract: silver_usa_structures | `contracts/silver_usa_structures.yaml` |
| `fcc2bac` | Lake: register silver_usa_structures | by-hand comment lines in `refresh_lake.sh` and `optimize.sh` |
| `af1c85a` | Buildings: switch to USA Structures (FEMA/ORNL), linked to NSI by location | `transform/40_buildings.sql` on USA Structures; the config notes |
| `19391aa` | Web export and map: buildings from USA Structures | `occ_cls` and `build_id` in the config, script and map; attribution |
| `22f4085` | Skill: buildings count | the buildings count in the skill |
| `bfa9c32` | Web layers: buildings from USA Structures | `web/data/buildings.pmtiles`, USA Structures, 20.24 MB |
| `c8480f9` | Docs: checks on the NSI data | the NSI checks in `08_spatial_joins/README.md` |
| `5e6ea95` | Map: subbasin panel, ranked list, gauge and NSI popups, About | the panel, the ranked list, the popups and About |
| `e0a3e43` | Map: name the AI assistant in About | the AI line in About |
| `1ef8fe4` | Publish the map to GitHub Pages | `.github/workflows/pages.yml` |
| `aa4d61e` | Transform: AOI outline | `transform/50_aoi_outline.sql`, from the TIGER/Line counties |
| `64dee4a` | Map: AOI outline, subbasin outline casing, smaller gauges | the AOI outline, outline casing and gauge size: config, card, script, map |
| `962d449` | Web layers: AOI outline | `web/data/aoi_outline.pmtiles`, first version |
| `7862858` | Card: buildings section for USA Structures | the buildings section of the card |
| `3557d55` | Source: Census cartographic boundary counties, by hand | `configs/17_census_cb_counties.yaml` and its `method_for` line |
| `777c80a` | Census cartographic boundary counties: silver | the silver notes and the `optimize.sh` comment |
| `96a49da` | Contract: silver_census_cb_counties | `contracts/silver_census_cb_counties.yaml` |
| `1d803b2` | Lake: register silver_census_cb_counties | the `refresh_lake.sh` comment |
| `4e5e87c` | AOI outline: shoreline-clipped Census counties | `transform/50_aoi_outline.sql` on the cartographic boundary counties |
| `4a5e65b` | Web layers: AOI outline along the shoreline | `web/data/aoi_outline.pmtiles`, along the shoreline |
| `33267c0` | Map: automatic basemap by zoom, with Light, Streets and Imagery overrides; hide basemap buildings | the basemap choice, Auto, and hidden basemap buildings |

---

## Without the agent

From the repo root, with `mgis` active:

```bash
scripts/10_export_web.sh list           # the layer names
scripts/10_export_web.sh buildings      # one layer, by its name in configs/_web.yaml
scripts/10_export_web.sh all            # every layer, one after the other
ls -l web/data/                         # the files and their sizes
python3 scripts/serve_web.py 8765       # then open http://localhost:8765/ ; Ctrl-C stops it
```

Never use `python3 -m http.server` for the map: it ignores HTTP Range requests,
which PMTiles needs.

The features in a tile file at its top zoom, counted by feature ID (a polygon
cut at a tile edge appears in several tiles, so count unique IDs, not rows). This
is the check the script runs; the answer must equal the lake row count, apart
from the documented sliver tolerance for the flood zones:

```bash
tippecanoe-decode -Z14 -z14 web/data/gauges.pmtiles \
  | sed -n 's/^{ "type": "Feature", "id": \([0-9][0-9]*\),.*/\1/p' | sort -u | wc -l
```

The grain checks for the two tables added in this step; `n_rows` must equal `keys`,
and the outline must have 1 row:

```bash
duckdb -c "LOAD ducklake; LOAD spatial;
ATTACH 'ducklake:data/catalog/groundwork.ducklake' AS lake (DATA_PATH 'data/lake/', READ_ONLY);
SELECT count(*) AS n_rows, count(DISTINCT build_id) AS keys FROM lake.buildings;
SELECT count(*) AS n_rows FROM lake.aoi_outline;"
```

The outline band against the point band, for the buildings with an NSI point, and
the buildings the points miss:

```bash
duckdb -c "LOAD ducklake; LOAD spatial;
ATTACH 'ducklake:data/catalog/groundwork.ducklake' AS lake (DATA_PATH 'data/lake/', READ_ONLY);
SELECT flood_band AS by_outline, flood_band_nsi AS by_points, count(*) AS buildings,
  round(sum(val_struct) / 1e9, 2) AS val_struct_billion
FROM lake.buildings WHERE matched GROUP BY ALL ORDER BY 1, 2;
SELECT count(*) AS sfha_by_outline_not_by_points
FROM lake.buildings WHERE matched AND flood_band = 'SFHA' AND flood_band_nsi <> 'SFHA';"
```

A new by-hand source (USA Structures here), end to end:

```bash
scripts/01_ingest_bronze.sh usa_structures                          # bronze
scripts/02_optimize_silver.sh --force --if-changed usa_structures   # silver
./checks.sh                                                         # the contract gate
scripts/03_build_datalake.sh refresh silver_usa_structures          # the lake
./transform.sh                                                      # rebuilds what reads it
scripts/10_export_web.sh buildings                                  # then the web layer
```

Change the Overture release by hand: check the newest with
`scripts/01_ingest_bronze.sh latest`, change the release in the `source.url` of
`configs/01_overture_buildings.yaml`, then run the ingest for that layer, the
optimize step, the gate, the lake refresh and `./transform.sh`, and re-export the
web layers. The nightly never moves the pin.

To try a change to a transform safely, copy it to a scratch file, change the
output table to its `lake.dev_` name in it, run it, compare it with the real
table, then drop the dev table. Keep the scratch file out of `transform/`.
