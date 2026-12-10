---
name: 02-write-optimal-geoparquet
description: Take a bronze vector file and write the optimized silver version - CRS unified to the card's silver CRS, Hilbert-sorted, zstd, bbox column, sized row groups - then prove the improvement. Use when the user says "optimize [file]," "write optimal geoparquet," "sort the buildings," or "build silver from bronze [source]." One file per task.
---

Source: Matt Forrest, SpatialLab pipelines roadmap (https://forrest.nyc/go/spatial-lab/).
Adapted by Pamela Green to run for any area of interest (Rhode Island is the worked example).

# Write Optimal GeoParquet

Bronze stays a raw carbon copy. This skill writes the optimized copy to
`data/silver/`, and every tunable number comes from
`cards/02-card-geoparquet.md`. If the user wants different numbers, they
edit the card, not this skill.

## Steps

1. Read the source config in `configs/` for this dataset (you need
   `crs.native`, and `silver.merge_duplicates_on` if it has one) and read
   `configs/_aoi.yaml` (you need the AOI bounds and `silver_crs`). Read
   the card.
2. Restate in 3 bullets: input file, native CRS and whether a transform
   to the silver CRS (`silver_crs` in `configs/_aoi.yaml`) is needed
   and whether it's a polygon layer (repair) and whether same-ID rows
   are merged (the config has `silver.merge_duplicates_on`), output
   file. Wait for approval.
3. Build the command from the template. Substitute only: file names,
   the native CRS, the silver CRS from `configs/_aoi.yaml`, and the AOI
   bounds. Numbers (compression, row groups) come from the card as
   written.
4. Show the command, wait, run it.
5. Run the verify block. Report the comparison table and stop.

## The command template

```bash
duckdb -c "
INSTALL spatial; LOAD spatial;
COPY (
  SELECT
    * EXCLUDE (geometry),
    ST_Transform(geometry, '{crs.native}', '{aoi.silver_crs}', always_xy := true) AS geometry,
    struct_pack(
      xmin := ST_XMin(ST_Transform(geometry, '{crs.native}', '{aoi.silver_crs}', always_xy := true)),
      ymin := ST_YMin(ST_Transform(geometry, '{crs.native}', '{aoi.silver_crs}', always_xy := true)),
      xmax := ST_XMax(ST_Transform(geometry, '{crs.native}', '{aoi.silver_crs}', always_xy := true)),
      ymax := ST_YMax(ST_Transform(geometry, '{crs.native}', '{aoi.silver_crs}', always_xy := true))
    ) AS bbox
  FROM read_parquet('data/bronze/{input_file}')
  ORDER BY ST_Hilbert(
    ST_Transform(geometry, '{crs.native}', '{aoi.silver_crs}', always_xy := true),
    {{min_x: {aoi.west}, min_y: {aoi.south}, max_x: {aoi.east}, max_y: {aoi.north}}}::BOX_2D
  )
) TO 'data/silver/{output_file}'
  (FORMAT PARQUET, COMPRESSION zstd, ROW_GROUP_SIZE 100000);
"
```

Already in the silver CRS in bronze (check the config's `crs.native`
against `silver_crs` in `configs/_aoi.yaml`): use the simpler form —
drop every `ST_Transform` wrapper and use `geometry` directly. Do not
transform data that's already in the target CRS.

Existing bbox-style column in bronze (`bbox`, `geometry_bbox`, `Shape_bbox`, ...) — DESCRIBE first:
- Transform needed: drop it and rebuild `bbox` in the silver CRS (the template as written, plus the column in `EXCLUDE`).
- No transform: run the outward-rounding check against the geometry's extent:
  `count(*) FILTER (WHERE b.xmin > ST_XMin(geometry) OR b.xmax < ST_XMax(geometry) OR b.ymin > ST_YMin(geometry) OR b.ymax < ST_YMax(geometry))`
  0 rows outside -> keep the values and rename to `bbox` (`* EXCLUDE (b), b AS bbox`; no rename if already `bbox`).
  Otherwise -> rebuild as double (`EXCLUDE (b)` + the `struct_pack` without `ST_Transform`).
Record any drop or rename in that source's config `notes:`.

Polygon layers (check `ST_GeometryType` in bronze: every row POLYGON or
MULTIPOLYGON): wrap the silver geometry in
`ST_Multi(ST_CollectionExtract(ST_MakeValid(...), 3))` everywhere the
template uses it (the geometry, the bbox and the Hilbert sort), so
invalid polygons are fixed and every row is a MULTIPOLYGON. With a
transform, the repair goes outside the `ST_Transform`. Point and line
layers are not repaired.

Same-ID rows (the config has `silver: merge_duplicates_on: {id_column}`):
merge the rows that share that column into one geometry, but only if they
agree everywhere else. `{other_columns}` is every column except `geometry`
and any bbox-style column (DESCRIBE first). Check before writing anything:

```bash
# Rows that share the ID must match on every other column.
# Zero rows back = safe to merge.
duckdb -c "
WITH m AS (SELECT {other_columns}, count(*) AS n
           FROM read_parquet('data/bronze/{input_file}') GROUP BY ALL)
SELECT \"{id_column}\" FROM m GROUP BY 1 HAVING count(*) > 1;"
```

If it returns any IDs, stop: name them, do not write silver, and ask (the
rows differ in some column, so merging would lose information). If it
returns none, count what will be merged and report it:

```bash
duckdb -c "
WITH m AS (SELECT {other_columns}, count(*) AS n
           FROM read_parquet('data/bronze/{input_file}') GROUP BY ALL)
SELECT count(*) FILTER (WHERE n > 1) AS merged_ids,
       coalesce(sum(n - 1), 0) AS extra_rows FROM m;"
```

Then replace `FROM read_parquet('data/bronze/{input_file}')` in the command
template with the merged rows. Single rows keep their geometry as
delivered; only groups of two or more are made valid and unioned:

```sql
FROM (
  SELECT {other_columns},
         CASE WHEN count(*) > 1 THEN ST_Union_Agg(ST_MakeValid(geometry))
              ELSE any_value(geometry) END AS geometry
  FROM read_parquet('data/bronze/{input_file}') GROUP BY ALL
)
```

The bronze bbox column isn't carried through the merge, so `bbox` is rebuilt
in the silver CRS (the "rebuild" branch of the bbox rule). The polygon
repair still wraps the result, so a union that comes out as one polygon
is stored as a MULTIPOLYGON.

Output naming: `silver_` + the source name (`bronze_census_tracts` →
`silver_census_tracts.parquet`).

## Verify block (run all of them, report as one table)

```bash
# 1. Row count matches bronze exactly (with a merge: bronze_rows minus extra_rows)
duckdb -c "SELECT
  (SELECT count(*) FROM read_parquet('data/bronze/{input_file}')) AS bronze_rows,
  (SELECT count(*) FROM read_parquet('data/silver/{output_file}')) AS silver_rows;"

# 2. File sizes side by side
ls -lh data/bronze/{input_file} data/silver/{output_file}

# 3. The payoff: same small-area query, both files, timed
# (.timer is a CLI dot command; it only works on stdin, not with -c)
# The window is 0.1° × 0.1°, centred on the centre of the AOI box in
# configs/_aoi.yaml (the same window scripts/02_optimize_silver.sh uses).
# Compute it from the AOI values; never type coordinates by hand:
#   {win_w} = (west + east) / 2 - 0.05    {win_e} = (west + east) / 2 + 0.05
#   {win_s} = (south + north) / 2 - 0.05  {win_n} = (south + north) / 2 + 0.05
# The coordinates are in degrees and assume silver_crs is EPSG:4326.
# Bronze side: use the bronze geometry column ({native_geometry}, usually
# `geometry`) and, if bronze isn't in the silver CRS, transform the
# window into crs.native, or the query silently returns 0 rows.
# Silver side: the bbox test is a fast first pass, and the exact
# ST_Intersects makes the result match the bronze query (and the script).
# Use <= and >=: strict < and > drop features sitting on the window's edge.
duckdb <<'EOF'
LOAD spatial; SET enable_progress_bar=false;
.timer on
SELECT count(*) FROM read_parquet('data/bronze/{input_file}')
WHERE ST_Intersects({native_geometry},
  ST_Transform(ST_MakeEnvelope({win_w}, {win_s}, {win_e}, {win_n}),
               '{aoi.silver_crs}', '{crs.native}', always_xy := true));
SELECT count(*) FROM read_parquet('data/silver/{output_file}')
WHERE bbox.xmin <= {win_e} AND bbox.xmax >= {win_w}
  AND bbox.ymin <= {win_n} AND bbox.ymax >= {win_s}
  AND ST_Intersects(geometry, ST_MakeEnvelope({win_w}, {win_s}, {win_e}, {win_n}));
EOF

# 4. Polygon layers only: no invalid geometry left (must be 0)
duckdb -c "LOAD spatial; SELECT
  count(*) FILTER (WHERE NOT ST_IsValid(geometry)) AS invalid,
  count(*) FILTER (WHERE ST_IsEmpty(geometry)) AS empty
FROM read_parquet('data/silver/{output_file}');"
```

When bronze is already in the silver CRS, drop the `ST_Transform`
around the window and use `ST_MakeEnvelope({win_w}, {win_s}, {win_e}, {win_n})`
directly.

Report: rows (must match; with a merge, how many IDs were merged and how
many extra rows were folded), sizes, both timings, and for polygon layers
the invalid (must be 0) and empty counts. If silver isn't smaller
AND faster on the windowed query, say so plainly — don't explain it
away. Something's off and the user should look.

## This skill never

- Invents CRS codes (source config or `configs/_aoi.yaml`, or ask),
  changes card numbers, writes into data/bronze/, drops or renames
  columns other than the bbox rule above (or an explicit user decision
  recorded in the config), merges rows by any rule other than the
  config's `merge_duplicates_on`, or processes two files in one task