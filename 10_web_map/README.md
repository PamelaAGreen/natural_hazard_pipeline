# 10 — The Web Map

Turn the gold tables into a static map: vector tiles in PMTiles files, a small
JSON table, and a MapLibre page that reads them straight from a folder. Add a
building layer (one polygon per building, with a flood band), an outline of the
area of interest, and a choice of basemaps. Publish the folder with GitHub
Pages. The code works for any area of interest; Rhode Island is the worked
example. I learned the pipeline techniques behind this repo by working through
the exercises in [Matt Forrest's SpatialLab (Modern GIS)](https://forrest.nyc/go/spatial-lab/);
the ideas and decisions in this step are mine.

## The idea

**A static map has no server.** The lake stays the source of truth. A script
reads chosen gold and silver tables, writes **PMTiles** files, and the browser
fetches only the tiles it needs. A **PMTiles** file is one file holding every
tile of a layer, with an index at the front. The page asks for byte ranges
(HTTP Range requests), so a 20 MB file costs the visitor a few hundred KB at a
time. Any host that serves files and honors Range requests works, and GitHub
Pages does.

**The config selects; `transform/` decides.** `configs/_web.yaml` lists, for
each layer, the source table, a filter, and the columns to keep (with rounding
for dollar values). Every rule (flood bands, occupancy groups, the building
link) stays in `transform/`. The tippecanoe settings live in
`cards/10-card-pmtiles.md`, and the script holds the same numbers.

**A file reaches `web/data/` only after its checks pass:** rows exported equal
lake rows, features at the maximum zoom equal lake rows (with one narrow,
listed tolerance), and the size is under the card's target. A failed check
leaves the old file alone.

**The flood bands** are the ones from step 08: `SFHA` (FEMA's 1% annual chance
zones), `0.2 PCT` (shaded X, the 0.2% chance) and `OUTSIDE`. **The 500-year
extent is the SFHA plus the 0.2% band.** On the map, the band buttons read
"100-year (SFHA)", "Additional risk in a 500-year flood" and "500-year". The
towns are not colored by "Outside both"; the building outlines still show it.

**The coloured areas are towns**, the Census county subdivisions (39 in Rhode
Island), joined to flood exposure, NFIP policies in force and NFIP claims in
`lake.unit_flood_summary` (transform 64). The map prints those numbers; the
shares, ratios and percentages are computed in the transform, not in the
browser.

**A building's flood band follows FEMA's any-part rule:** a building counts in
a zone if any part of its outline touches it, so `flood_band` on a building is
from the outline. The older point method (the NSI point's band) stays as
`flood_band_nsi` so the two can be compared.

## What's in here

```
10_web_map/
├── README.md                    ← this overview, the design, results
└── 10_web_map_runbook.md        ← the prompts, in order
```

Used by this step (elsewhere in the repo):

- `cards/10-card-pmtiles.md`: the tippecanoe settings for each layer, with the
  reason for each flag and the size target.
- `configs/_web.yaml`: the layers, their source tables, filters and columns.
- `scripts/10_export_web.sh`: `list`, `<layer>` or `all`. Reads the lake
  read-only, writes to `data/_tmp/`, runs tippecanoe, checks, then moves the
  file into `web/data/`.
- `.claude/skills/10-export-web-layers/`: the agent skill for the script.
- `rules/02-web.md`: five rules for the web export, imported by `CLAUDE.md`.
- `transform/40_buildings.sql`: `lake.buildings`. Its header holds the design,
  verbatim.
- `transform/50_aoi_outline.sql`: `lake.aoi_outline`. Its header holds the
  design, verbatim.
- `configs/16_usa_structures.yaml` and `configs/17_census_cb_counties.yaml`:
  two sources added by hand, with their silver tables, contracts
  (`contracts/silver_usa_structures.yaml`,
  `contracts/silver_census_cb_counties.yaml`) and lake registration. A new
  `land_arcgis_paged` method in `scripts/01_ingest_bronze.sh` pages by
  OBJECTID.
- `configs/01_overture_buildings.yaml`: the pinned release moved to
  2026-12-16.0.
- `web/`: `index.html`, `css/style.css`, `js/config.js` (every label, color and
  setting), `js/app.js`, and `data/` (the tiles and the JSON).
- `scripts/serve_web.py`: a local server that honors Range requests, because
  `python3 -m http.server` does not.
- `.github/workflows/pages.yml`: publishes `web/` with GitHub Pages.

## The web layers

Six files in `web/data/`, 49,700,309 bytes (47.40 MB) in all. 1 MB is 1,048,576 bytes.
"Features" is what I counted by decoding the file's tiles at the maximum zoom
or, for the JSON, the rows; the lake row counts are in the checks the script
prints.

| Layer | Source table | Columns | Features | Zoom | Size |
|---|---|---:|---:|---|---:|
| `towns` | `lake.unit_flood_summary`, `unit_type = 'county_subdivision'` | 43 | 39 | 7–12 | 0.21 MB |
| `unit_not_assigned` (JSON) | `lake.unit_flood_summary`, `unit_type = 'county_unassigned'` | 11 | 5 | none | 0.001 MB |
| `flood_zones` | `lake.silver_fema_nfhl`, filtered to the SFHA and 0.2% polygons | 3 | 7,185 (+2 allowed misses) | 8–14 | 6.99 MB |
| `structures` | `lake.structures_master`, `in_aoi AND NOT is_phantom` | 10 | 360,549 | 11–14 | 19.88 MB |
| `buildings` | `lake.buildings` | 12 | 397,288 | 13–14 | 20.24 MB |
| `aoi_outline` | `lake.aoi_outline` | 1 | 1 | 6–14 | 0.08 MB |

Notes on the table:

- `towns` has each town's exposure by band (buildings, homes, value, people),
  the shares of the town's totals (one decimal), the policies in force, the
  policy ratio and change, and the claims, so the map needs no join in the
  browser. A value that is NULL in the lake (for example the policy ratio of a
  town with under 50 buildings in the 100-year zone) is left out of the tile,
  and the map draws that town hatched.
- `unit_not_assigned` is the one JSON file: the policies and claims that have a
  county but could not be placed in a town (one row per county, no shape). The
  map prints their totals under the ranked list and in About, and takes the
  policy and claims dates from it.
- `huc12`, `huc12_occupancy` and `gauges` are still in `configs/_web.yaml`
  and the export script, but their files are no longer in `web/data/` and the
  map does not read them. Run `scripts/10_export_web.sh huc12` (or the others)
  to make them again.
- `flood_zones` keeps three columns (`FLD_ZONE`, `ZONE_SUBTY`, `SFHA_TF`). The
  filter repeats the 0.2% band rule from `transform/10_structures_master.sql`
  only to choose which polygons to draw.
- `structures` are the NSI points, labeled "NSI structures (points)" on the
  map, off by default.
- `buildings` keeps `occ_cls`, `matched`, `n_nsi`, `use_type`, `occ_codes`,
  `flood_band`, `flood_band_nsi`, `val_struct` and the four population columns.
  `build_id`, `main_occtype` and `val_cont` stay in the lake. The address
  fields in the USA Structures source (`PROP_ADDR`, `PROP_CITY`, `PROP_ZIP`)
  are never exported.
- For tiled layers, integers, decimals and rounded values are cast to DOUBLE;
  the JSON keeps integers.

## The gold tables added in this step

### `lake.buildings`

One row per building (grain key `build_id`, the USA Structures `BUILD_ID`);
397,288 rows, 16 columns:

| Column | What it is |
|---|---|
| `build_id`, `occ_cls` | the building's ID and the source's occupancy class |
| `matched` | true if at least one in-AOI, non-phantom NSI point links to the building |
| `n_nsi` | how many NSI points link to it |
| `use_type` | `Residential`, `Non-residential` or `Mixed`, from the linked points' base occupancy codes |
| `occ_codes` | the distinct occupancy codes of the linked points |
| `main_occtype` | one occupancy type, for the lake only |
| `flood_band` | `SFHA`, `0.2 PCT` or `OUTSIDE`, from the building outline (any part) |
| `flood_band_nsi` | the same band from the NSI point, kept for comparison |
| `val_struct`, `val_cont` | structure and contents value, summed over the linked points |
| `pop2amu65`, `pop2amo65`, `pop2pmu65`, `pop2pmo65` | people at 2 AM and 2 PM, under 65 and 65 and over, summed |
| `geometry` | the building outline (MULTIPOLYGON, EPSG:4326) |

Grain check: 397,288 rows, 397,288 distinct `build_id`. Matched: 333,566.
Unmatched: 63,722 (16.0%; 52,904 of them residential, 83%). The sum of `n_nsi`
is 357,045, so 99.0% of the 360,549 in-AOI NSI points are linked, and 3,504 have
no building within 20 m. 17,404 buildings have two or more points (the most is
47); 12,859 of those (73.9%) have more than one occupancy code. By `use_type`:
Residential 298,935, Non-residential 27,340, Mixed 7,291.

By `flood_band` (outline):

| Band | Buildings | Structure value | Matched | Unmatched |
|---|---:|---:|---:|---:|
| `SFHA` | 18,951 | $12.52 billion | 15,119 | 3,832 |
| `0.2 PCT` | 15,418 | $9.59 billion | 12,782 | 2,636 |
| `OUTSIDE` | 362,919 | $148.88 billion | 305,665 | 57,254 |

The first version of this table was built on Overture outlines, and the
runbook shows it; Overture missed whole areas (see the results), so the
outlines are now USA Structures, with the same design.

### `lake.aoi_outline`

One row, two columns (`name`, `geometry`): the union of the AOI counties from
the Census cartographic boundary file (`lake.silver_census_cb_counties`, 5
counties, GEOIDs 44001, 44003, 44005, 44007 and 44009), clipped to the
shoreline. 14 parts, 1,289 vertices, 2,843.4 km² (measured in EPSG:5070). It is
for drawing the edge of the area, not for measuring.

## Decisions

- **The config selects, `transform/` decides.** Only columns listed in
  `configs/_web.yaml` leave the lake. A filter that looks like a rule is
  commented as a copy.
- **Web layers come only from lake tables.** Never from bronze or raw files.
  `web/data/` is the one exception to the "no GeoJSON, no CSV" rule, and
  exports run by hand, never in the nightly. Tiles are committed only with my
  word.
- **Tiled numbers are DOUBLE.** Tippecanoe reads FlatGeobuf integers as
  strings, so the script casts them. Booleans come through as `true` and
  `false`; NULLs are left out of the tiles, so the page treats a missing field
  as empty.
- **A narrow tolerance, not a filter, for the slivers.** Two flood-zone
  polygons collapse at zoom 14. A miss is allowed only if the polygon is under
  10 m² and has no structure inside, and every one is printed as an `ALLOWED`
  line. Any other miss fails. The tolerance is set for the flood zones only
  (and was allowed for buildings, but none are needed now).
- **A building's band is from its outline** (FEMA's any-part rule); the point
  band stays for comparison. A 1 m sensitivity run shrinks each outline 1 m
  inward: 96.5% of SFHA buildings (18,288 of 18,951) and 98.0% of 500-year
  buildings (33,679 of 34,369) still touch the zone, so a few percent depend on
  a marginal touch.
- **USA Structures over Overture.** Overture left 8,782 NSI points (2.4%)
  without a building, and whole tracts nearly empty. USA Structures (FEMA and
  ORNL) has 397,288 buildings for the state. It is added by hand, outside the
  nightly, with its own silver table, contract and lake registration.
- **USA Structures only; no combining with Overture.** Neither source is
  consistently better. USA Structures outlines are blocky and can be offset;
  Overture splits some buildings into pieces and misses others. Combining them
  would mix the two qualities and add complexity (which outline wins, how to
  merge pieces, what to do with an outline in only one source), so the layer
  uses one source and one rule. The comparison is under "Building outline
  accuracy" below.
- **The link is by location, not by ID.** An NSI point links to the nearest
  building within 20 m (ties go to the lowest `BUILD_ID`), measured in
  `measure_crs`. The NSI `usastrucid` matches a `BUILD_ID` for only 12.9% of
  points; where both links exist, 99.97% agree, so the ID is right where it
  exists and location covers nearly everything.
- **Trimmed columns.** Dropping three columns from the buildings layer cut it
  from 48.31 MB to 21.48 MB (56%). A clicked building can no longer be traced
  to the lake by ID.
- **The Overture pin moves by hand.** Release 2026-10-21.0 was removed from S3,
  and the nightly reported DEGRADED. I moved the pin to 2026-12-16.0 and
  rebuilt everything downstream, then re-exported.
- **Town totals count buildings by outline.** `lake.unit_flood_summary` comes
  from the building layer (the any-part rule), so the town numbers match the
  outlines. The older subbasin tables (`lake.huc12_summary`) counted NSI points
  and are no longer on the map.
- **Towns, not subbasins.** Policies and claims are reported by county and
  census tract, not by watershed, so the map's areas became towns. The
  subbasin and gauge layers left the map; their tables and exports stay in the
  pipeline.
- **One color scale for three views.** The 100-year, additional-risk and
  500-year views share breaks computed from the 500-year values, so the colors
  compare. The insurance and claims measures do not depend on the band; the
  policy ratio and the change in policies have fixed classes, and a town with
  no value is hatched, never colored as zero.
- **Policies are estimates by town.** Policies and claims are located by census
  tract and split across towns by where the tract's buildings are (transforms
  60 to 64), so a town's figure is an estimate. A policy is an insured unit,
  not a building, so a ratio of 100 or more means many policies per building,
  not full coverage.
- **One merged basemap style.** OpenFreeMap's Positron (Light) and Liberty
  (Streets) share one vector source. The page loads both layer sets into one
  style and switches visibility by zoom: Auto shows Light below zoom 13 and
  Streets from 13, and Light, Streets and Imagery are fixed overrides. Switching
  styles would drop the data layers and flash.
- **USGS imagery, not Esri.** USGS Imagery Only is served to zoom 16 and fades
  out by 17. I did not use Esri World Imagery: the published agreements I read
  give no permission for keyless raw tile use on a public site.
- **The basemap's own buildings are hidden in every mode.** OpenStreetMap's
  buildings are patchy and look like our data.
- **The AOI outline is drawn from shoreline-clipped counties.** The TIGER/Line
  counties include coastal water (4,001.5 km² against 2,843.4 km²); 1,159.2 km²
  of the old outline lies outside the new one.
- **All words are in `config.js`.** Labels, hints, legend text, popup fields
  and About text can change without touching `app.js`.
- **Published with GitHub Actions.** The workflow runs when anything under
  `web/` changes on `main`, and by hand.

## Results

**The live map:** <https://pamelaagreen.github.io/natural_hazard_pipeline/>

**NSI points undercount flood exposure.** For matched buildings (those with at
least one NSI point), the band by outline against the band by point:

| | By outline | By point | Missed by points |
|---|---:|---:|---:|
| SFHA, buildings | 15,119 | 12,155 | 2,987 (19.8%) |
| SFHA, structure value | $12,522.0M | $7,299.0M | $5,238.2M (41.8%) |
| SFHA, people at night | 46,423 | 30,765 | 15,748 |
| SFHA, people by day | 62,244 | 33,716 | 28,621 |
| 500-year, buildings | 27,901 | 24,610 | 3,307 (11.9%) |
| 500-year, structure value | $22,114.2M | $18,111.5M | $4,010.3M (18.1%) |
| 500-year, people at night | 87,688 | 71,185 | 16,569 |
| 500-year, people by day | 123,139 | 95,458 | 27,708 |

"Missed by points" counts buildings the outline puts in the zone and the point
puts outside it. It is not "by outline minus by point", because a few buildings
go the other way (23 in the SFHA case). Counting every building (matched or not), 18,951 are in the SFHA by outline
and 34,369 in the 500-year extent. The cross-tab of matched buildings (outline
band, point band) has 12,132 SFHA/SFHA, 1,856 SFHA/0.2 PCT, 1,131
SFHA/OUTSIDE, 10,591 0.2 PCT/0.2 PCT, 2,176 0.2 PCT/OUTSIDE and 305,649
OUTSIDE/OUTSIDE, with 15 0.2 PCT/SFHA, 8 OUTSIDE/0.2 PCT and 8 OUTSIDE/SFHA.

**Overture against USA Structures coverage.**

- Overture left 8,782 of 360,549 in-AOI NSI points (2.4%) without a building;
  USA Structures leaves 3,504 (about 1.0%) with none within 20 m.
- Of 247 census tracts, 11 had more than 25% of their points unmatched on
  Overture, all in county 44007. The worst was 44007015000, 72.2% (904 of
  1,252 points). The 11 hold 12,214 points, 5,867 of them unmatched (48.0%).
  With USA Structures, 125 of those 12,214 (1.0%) have no building within 20 m.
- In the three worst tracts USA Structures has 1,363, 1,118 and 963 polygons,
  against 181, 172 and 194 Overture buildings and 1,252, 1,003 and 915 NSI
  points. In a comparison tract (44007011901) the three agree within about 4%:
  1,142, 1,154 and 1,108.
- Matched buildings: Overture 328,908, USA Structures 333,566.

**The export checks.** All seven files pass: rows exported equal lake rows, the
feature count at the maximum zoom equals lake rows (the flood zones with 2
allowed sub-pixel misses, `44005C_126` and `44005C_331`), and every size is
under the card's target.

## Limits

**Building outline accuracy.** I compared the two sources in the AOI counties
(measured in EPSG:5070). Where both have a building, taking for each USA
Structures building the Overture building it overlaps most (364,557 of
397,288), the centroids are a median 2.8 m apart (90th percentile 6.0 m), the
USA Structures outlines are a median 8% larger, and the median overlap
(intersection over union) is 0.54 (10th to 90th percentile: 0.25 to 0.75). The
flood band is set by the outline, so an offset outline can change a
building's band. The 1 m test shows how much: shrinking each outline by 1 m
still leaves 96.5% of 100-year (SFHA) buildings and 98.0% of 500-year
buildings touching the zone. The outlines are approximate, and the map's About
panel says they can be offset by a few metres from the imagery.

## Lessons

- **Collapsed slivers look like a missing-data bug.** The flood-zone check
  failed by two polygons, 0.1 m² and 7.8 m², too thin for one zoom-14 pixel
  (about 0.45 m). They were valid, with no structure inside. I did not loosen
  the check; I wrote a narrow tolerance, tested that it fails when it should,
  and listed the polygons in every report.
- **Integers and booleans change type on the way into tiles.** FlatGeobuf
  integers become strings in tippecanoe, so they are cast to DOUBLE;
  `matched` stays a real boolean; NULLs vanish. The card and config first said
  "cast to integer", which was wrong, and the first small build showed it.
- **A `.gitignore` line without a slash hid a folder.** `data/` also matched
  `web/data/`. The fix was `/data/`. And Python's built-in server ignores Range
  requests, so the map would not start against it.
- **A card's estimate from one county was far off.** I scaled Providence County
  to about 20 MB for the whole AOI; the real buildings build was 48.31 MB with
  15 columns, and 21.48 MB after trimming. Measure on the real build.
- **The Overture release was removed from S3.** The pinned release vanished and
  the nightly reported DEGRADED, but the contract gate passed the table because
  its freshness limit is long. A pin on a release is a promise someone else
  can break.
- **Check data on the ground.** The Overture gap hid in the overall
  figure (2.4% unmatched) and showed up by tract (up to 72.2%). A probe of USA Structures against the three worst tracts
  and a comparison tract took six requests and decided the source.
- **A source switch leaves stale numbers behind.** After the switch, the card,
  skill and notes still held Overture counts. The check is to search the repo
  for the old number, then to re-measure the ones that cannot just be replaced.
- **A claim in a note can be nearly true.** I wrote that ALAND and AWATER were
  "the same values" in two Census files; they differ by under 0.01%. The note
  now says they are the same measure.
- **Define a term once.** My first 500-year sensitivity counted only the 0.2%
  band (14,989 of 15,418), not the SFHA plus the 0.2% band that the header
  defines. Redone the right way it is 33,679 of 34,369.
- **Compute totals by query, never by hand.** Same lesson as step 08, and the
  reason every number here was re-queried before it was written.

## Not done here

- **RIGIS imagery.** The state's own imagery could replace the USGS imagery
  past zoom 16; not done.
- **Combining Overture and USA Structures outlines.** Decided against it (see
  Decisions); the layer uses USA Structures alone.
- **Phantoms with a USA Structures building nearby.** 287 of the 1,268 in-AOI
  phantoms have a USA Structures building within 20 m. They stay phantoms,
  because `transform/10_structures_master.sql` still uses Overture.
- **Subbasins and gauges on the map.** The map no longer shows them, and the
  gauge-gap outline went with them. `lake.huc12_summary`, `lake.huc12_occupancy`
  and the gauge tables are still built nightly.
- **Policies and claims not placed in a town.** Records with a county but no
  usable tract are counted for the county only (the `unit_not_assigned` file);
  records with no county are in no total.
- **A look at the town layer in a browser.** The tiles and the page's
  numbers were checked against the lake; how the hatching and the colors look
  was not checked by tool.
- **Other browsers and devices.** Tested in headless Chrome only; no Safari,
  Firefox, real phone, or keyboard-only pass on the basemap radios.
- **The nightly does not re-export the tiles.** They are exported by hand, so
  they can lag the lake.
