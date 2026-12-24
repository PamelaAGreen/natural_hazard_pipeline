# Card: PMTiles (web layers)

The decisions, in order, with starting values. No hard rules exist; these are untested starting points until the first build proves them. Adjust for your data and prove changes with numbers. Flags checked against tippecanoe v2.79.0 (`tippecanoe --help`); this version reads FlatGeobuf and writes `.pmtiles`.

* **Input format:** DuckDB writes FlatGeobuf, EPSG:4326, straight from the lake; tippecanoe reads it directly.
  * Tippecanoe expects longitude/latitude, so never reproject at this step and never pass `--projection`. The lake is already `silver_crs`.
  * Tippecanoe reads integer columns from FlatGeobuf as strings (`"42"`, not `42`), whether INTEGER or BIGINT. For tiled layers cast every integer and decimal column to DOUBLE in the export SQL, so the tiles carry numbers. The JSON export keeps native integers.
  * This build also rejects some FlatGeobuf column types (`flatgeobuf has unsupported column type`); casting DECIMAL to DOUBLE avoids that too.
* **Columns:** only the columns the map needs, chosen in the export SQL, not with `--include`. A column that is not exported cannot bloat a tile.
  * Dollar values: round to whole dollars, `round(x)::DOUBLE` for tiles and `round(x)::BIGINT` for JSON. Why: `1234` is smaller than `1234.5678` in every tile, and nobody reads cents on a map. A whole-number DOUBLE is written as `1234` in the tile.
  * Shares and percentages: round to one decimal place (`round: 1` in `configs/_web.yaml`), `round(x, 1)::DOUBLE` in tiles and in JSON. Why: `54.0` reads better than `54` where towns are compared, and `33.4567` is longer in every tile for no gain.
* **One layer, one file:** one `.pmtiles` per layer, every run with these three flags.
  * `--layer=<name>`: a fixed layer name, so the style never depends on a file name.
  * `--force`: overwrite the previous build. `--allow-existing` is not supported for PMTiles in this version.
  * `--output=<layer>.pmtiles`: the extension picks the format.
* **Sizes:** every size target on this card uses 1 MB = 1,048,576 bytes (so 50 MB = 52,428,800 bytes).
* **Tile limits:** leave the 500 KB / 200,000-feature defaults on. Why: an overflowing tile should fail loudly or be thinned by a named flag, never be silently oversized.

## HUC12 polygons (76 features, zoom 7-12, under 1 MB)

* `--minimum-zoom=7 --maximum-zoom=12`: the range from the plan.
* `--detect-shared-borders`: neighbouring watersheds share one edge, so simplification cannot open gaps or overlaps between them.
* `--simplify-only-low-zooms`: full geometry at zoom 12, so the max-zoom tiles from neighbouring tiles line up.
* `--no-tiny-polygon-reduction`: never collapse a small watershed into a pixel; all 76 must stay as real polygons.
* No `--drop-*` or `--coalesce-*` flag: 76 features cannot overflow a tile, and any of those flags would only add a way to lose one.

## FEMA flood-zone polygons (7,187 features, 3.6M vertices, zoom 8-14, under 50 MB)

* `--minimum-zoom=8 --maximum-zoom=14`: the range from the plan.
* `--detect-shared-borders`: zone polygons tile the floodplain edge to edge; aligned borders stop hairline gaps showing between zones.
* `--simplify-only-low-zooms`: simplify below zoom 14 to keep tiles small; zoom 14 keeps full vertex detail.
* `--no-tiny-polygon-reduction-at-maximum-zoom`: small polygons are reduced to pixel-size marks at low zoom (default) but kept real at zoom 14.
* `--drop-smallest-as-needed`: only in a tile that overflows, drop its smallest polygons first. Why not `--coalesce-smallest-as-needed`: merging a sliver into a neighbour risks handing it the neighbour's flood zone, which makes the map wrong.
* Export only the columns the legend needs (zone, subtype, SFHA flag). After geometry, extra attribute columns are the main size risk.
* **Allowed misses at zoom 14 (the one tolerance on this card, used by flood zones and buildings):** a polygon may be missing from the zoom-14 tiles only if its area is under 10 m² (measured in `measure_crs`, `configs/_aoi.yaml`) and no structure in `lake.structures_master` falls inside it. Any other missing polygon still fails.
  * Why: a sliver thinner than a pixel cannot be drawn. One zoom-14 pixel is 40,075,017 m × cos(latitude) / 2^14 / 4096, about 0.45 m (0.2 m²) at Rhode Island's latitude, and tippecanoe collapses a polygon thinner than that to nothing. It is not dropped for tile size: a rebuild without `--drop-smallest-as-needed` gave the same result.
  * Found in Rhode Island: 44005C_126 (0.10 m², a 0.4 m × 1.9 m fragment) and 44005C_331 (7.8 m², 579 m long and about 1 cm wide). Both are valid polygons with no structure inside.
  * Every allowed miss is printed as an `ALLOWED` line with its `FLD_AR_ID` and area, so none is hidden. The area and structure test is applied only to this layer.

## Gauge points (506 features, zoom 7-14, under 1 MB)

* `--minimum-zoom=7 --maximum-zoom=14`: the range from the plan.
* `--base-zoom=7`: points are kept at and above the base zoom. The default is the max zoom, which thins every lower zoom by 2.5x per level and would drop gauges.
* No `--drop-*`, `--cluster-*` or `--gamma` flag: the same reason; a gauge is never merged with a neighbour.

## Structure points (360,549 features, zoom 11-14, under 50 MB)

* `--minimum-zoom=11 --maximum-zoom=14`: the range from the plan.
* `--base-zoom=13`: every point is kept at zoom 13 and 14; thinning happens only below 13.
* `--drop-rate=2.5`: below the base zoom, keep 1 point in 2.5 per zoom step (about 40% at zoom 12, 16% at zoom 11). This is the default, written down so it is a decision.
* `--drop-densest-as-needed`: when a tile still overflows, thin the most crowded area first so downtown tiles stay under the limit and rural points stay.

## Building outlines (397,288 features, zoom 13-14, under 50 MB)

* `--minimum-zoom=13 --maximum-zoom=14`: an outline is not readable below zoom 13; the structure points carry the picture at lower zooms.
* No flags beyond the zoom range: no `--drop-*`, `--coalesce-*` or `--simplify-*`, so every building is kept at zoom 14. Why none: the real build needed none. All 397,288 buildings are in the zoom-14 tiles, with no allowed misses (see below), and tippecanoe printed no tile-size message (no tile went over the 500 KB limit, so no tile was coarsened).
* Columns: `occ_cls`, `matched`, `n_nsi`, `use_type`, `occ_codes`, the two flood bands and `val_struct`, plus the four population columns (see `configs/_web.yaml`). Dollar values are rounded and integers cast to DOUBLE as above; `matched` is a boolean. `build_id`, `main_occtype` and `val_cont` are left out; they stay in `lake.buildings`. Why: the 36-character ID on every feature at both zooms and the extra text columns were the cost. In the earlier Overture build (before the switch to USA Structures), with all 15 columns the file was 48.31 MB, 96% of the target, and six zoom-13 tiles in Providence went over 500 KB, so tippecanoe reduced their coordinate detail from 12 to as low as 10 to make them fit (no feature lost, but coarser outlines).
* **Result (Rhode Island build from USA Structures, 12 columns):** 20.24 MB (21,223,897 bytes) against the 50 MB target; 397,288 buildings, all present at zoom 14.
* **Allowed misses at zoom 14:** the sub-pixel rule from the flood-zone section applies here unchanged. A building may be missing from the zoom-14 tiles only if its area is under 10 m² (measured in `measure_crs`) and no structure in `lake.structures_master` falls inside it. Any other missing building still fails. The `build_id` of every allowed miss is printed as an `ALLOWED` line (read from the lake table, so it works though `build_id` is not a tile column).
  * Found in Rhode Island: none with USA Structures. (The earlier Overture build had two, 0.95 m² and 0.64 m², with no structure inside either.)

## AOI outline (1 feature, 1,289 vertices, zoom 6-14, under 1 MB)

* `--minimum-zoom=6 --maximum-zoom=14`: one zoom below the subbasins, so the outline is there as soon as the map shows the whole area, and up to the closest zoom of the building outlines.
* `--no-line-simplification --no-tiny-polygon-reduction`: keep all detail at every zoom. Why: it is one polygon with only 1,289 vertices (the Census cartographic boundary counties, clipped to the shoreline, unioned), so the full geometry costs almost nothing, and a simplified coastline would drift off the subbasin and flood-zone edges it is drawn over.
* No `--drop-*` or `--coalesce-*` flag: one feature cannot overflow a tile, and any of those flags would only add a way to lose it.
* Columns: `name` only.

## Town polygons (39 features, zoom 7-12, under 1 MB)

* `--minimum-zoom=7 --maximum-zoom=12`: the same range as the HUC12 polygons this layer replaces as the coloured areas; the map fades the fill out from zoom 12 and the buildings take over.
* `--detect-shared-borders`: neighbouring towns share one edge (they come from one Census file), so simplification cannot open gaps or overlaps between them.
* `--simplify-only-low-zooms`: full geometry at zoom 12, so the max-zoom tiles from neighbouring tiles line up.
* `--no-tiny-polygon-reduction`: never collapse a small town into a pixel; all 39 must stay as real polygons.
* No `--drop-*` or `--coalesce-*` flag: 39 features cannot overflow a tile, and any of those flags would only add a way to lose one.
* Columns: identity, the exposure counts, totals and shares, the policy and claims measures, 43 in all (see `configs/_web.yaml`). Whole numbers are `round: 0` and shares and percentages `round: 1`, one decimal place. Every column is a number or a short text, so attributes stay a small part of the file.
* **Result (Rhode Island, 43 columns):** 0.21 MB (217,460 bytes) against the 1 MB target; 39 features, all present at zoom 12.
* The county rows of the same table have no shape and are not in the tiles; they go to `web/data/unit_not_assigned.json` (a JSON table, no card section).

## Verify, don't trust

A built tileset proves itself: the file is under its size target, and the feature count at the max zoom matches the source. Check both for every layer.

* **Size:** `ls -l` each `.pmtiles` against the target above.
* **Count at max zoom:** decode the max-zoom tiles with `tippecanoe-decode` and compare with the DuckDB row count (HUC12 76, towns 39, FEMA 7,187, gauges 506, structures 360,549, buildings 397,288, AOI outline 1). Polygons cut at a tile edge appear in more than one tile, so count unique features, not tile rows. The only allowed shortfall is the sliver tolerance above (flood zones and buildings).
* **The as-needed flags can also act at the max zoom** if a tile overflows. If a count comes up short at the max zoom, raise `--maximum-tile-bytes` rather than accept the loss.
* **Run output:** tippecanoe prints a message when it drops or merges features; read it, don't skip it.

## Go deeper

- https://github.com/felt/tippecanoe
- https://docs.protomaps.com/pmtiles/
- https://flatgeobuf.org/
