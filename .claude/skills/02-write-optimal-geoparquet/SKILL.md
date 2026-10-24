---
name: 02-write-optimal-geoparquet
description: Take a bronze vector file and write the optimized silver version - CRS unified to the card's silver CRS, Hilbert-sorted, zstd, bbox column, sized row groups - then prove the improvement. Use when the user says "optimize [file]," "write optimal geoparquet," "sort the buildings," or "build silver from bronze [source]." One file per task.
---

# Write Optimal GeoParquet

Bronze stays a raw carbon copy. This skill writes the optimized copy to
`data/silver/`, and every tunable number comes from
`cards/02-card-geoparquet.md`. If the user wants different numbers, they
edit the card, not this skill.

## Steps

1. Read the source config in `configs/` for this dataset (you need
   `crs.native`) and read `configs/_aoi.yaml` (you need the AOI bounds
   and `silver_crs`). Read the card.
2. Restate in 3 bullets: input file, native CRS and whether a transform
   to the silver CRS (`silver_crs` in `configs/_aoi.yaml`) is needed
   and whether it's a polygon layer (repair), output file. Wait for
   approval.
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

Output naming: `silver_` + the source name (`bronze_hcad_parcels` →
`silver_hcad_parcels.parquet`).

## Verify block (run all of them, report as one table)

```bash
# 1. Row count matches bronze exactly
duckdb -c "SELECT
  (SELECT count(*) FROM read_parquet('data/bronze/{input_file}')) AS bronze_rows,
  (SELECT count(*) FROM read_parquet('data/silver/{output_file}')) AS silver_rows;"

# 2. File sizes side by side
ls -lh data/bronze/{input_file} data/silver/{output_file}

# 3. The payoff: same small-area query, both files, timed
# (.timer is a CLI dot command; it only works on stdin, not with -c)
# The window coordinates are in degrees and assume silver_crs is EPSG:4326.
# Bronze side: use the bronze geometry column ({native_geometry}, e.g.
# Shape for HCAD) and, if bronze isn't in the silver CRS, transform the
# window into crs.native, or the query silently returns 0 rows.
duckdb <<'EOF'
LOAD spatial; SET enable_progress_bar=false;
.timer on
SELECT count(*) FROM read_parquet('data/bronze/{input_file}')
WHERE ST_Intersects({native_geometry},
  ST_Transform(ST_MakeEnvelope(-95.40, 29.70, -95.30, 29.80),
               '{aoi.silver_crs}', '{crs.native}', always_xy := true));
SELECT count(*) FROM read_parquet('data/silver/{output_file}')
WHERE bbox.xmin < -95.30 AND bbox.xmax > -95.40 AND bbox.ymin < 29.80 AND bbox.ymax > 29.70;
EOF

# 4. Polygon layers only: no invalid geometry left (must be 0)
duckdb -c "LOAD spatial; SELECT
  count(*) FILTER (WHERE NOT ST_IsValid(geometry)) AS invalid,
  count(*) FILTER (WHERE ST_IsEmpty(geometry)) AS empty
FROM read_parquet('data/silver/{output_file}');"
```

When bronze is already in the silver CRS, drop the `ST_Transform`
around the window and use `ST_MakeEnvelope(-95.40, 29.70, -95.30, 29.80)`
directly.

Report: rows (must match), sizes, both timings, and for polygon layers
the invalid (must be 0) and empty counts. If silver isn't smaller
AND faster on the windowed query, say so plainly — don't explain it
away. Something's off and the user should look.

## This skill never

- Invents CRS codes (source config or `configs/_aoi.yaml`, or ask),
  changes card numbers, writes into data/bronze/, drops or renames
  columns other than the bbox rule above (or an explicit user decision
  recorded in the config), or processes two files in one task