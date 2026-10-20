#!/usr/bin/env bash
# optimize_geoparquet.sh
# =======================
# Write the optimized silver copy of one bronze vector layer, then prove
# the improvement. Script version of the 02-write-optimal-geoparquet
# skill, for running without the agent.
#
# What it does:
#   1. Finds the geometry column and any existing bbox-style column
#   2. Reads the source CRS from the file; transforms to EPSG:4326 only
#      if the data isn't already in it
#   3. Sorts rows on a Hilbert curve over the AOI from configs/_aoi.yaml
#   4. Builds a 4326 bbox column and writes ZSTD Parquet with
#      100,000-row row groups (the values on cards/02-card-geoparquet.md)
#   5. Checks: row counts, file sizes, and a timed windowed query on
#      bronze vs silver
#
# Usage (run from the repo root, with duckdb on your PATH):
#   scripts/optimize_geoparquet.sh <layer> [output_dir]
#
# Examples:
#   scripts/optimize_geoparquet.sh fema_nfhl
#   scripts/optimize_geoparquet.sh usace_nsi_structures cold_test
#
# <layer> is the bronze name without the prefix and extension:
#   data/bronze/bronze_fema_nfhl.parquet  ->  fema_nfhl
# Output: <output_dir>/silver_<layer>.parquet (default dir: data/silver)
#
# Differences from the skill:
#   - The bbox is always rebuilt as doubles. The skill's optimization
#     (keep an existing outward-rounded float32 bbox) is not applied, so
#     some files come out a little larger than the skill's version.
#   - The source CRS comes from the file's own metadata, not from the
#     source config. Check it against crs.native in configs/ if unsure.
#   - A geometry column with another name (e.g. HCAD's Shape) is renamed
#     to geometry in the output.
#
# Source of truth: the card holds the numbers and SKILL.md holds the
# rules. If either changes, update this script to match.

set -euo pipefail

# ---- Card values (keep in sync with cards/02-card-geoparquet.md) ----
TARGET_CRS="EPSG:4326"
COMPRESSION="zstd"
ROW_GROUP_SIZE=100000

# ---- Arguments ----
if [[ $# -lt 1 ]]; then
  echo "Usage: $0 <layer> [output_dir]   e.g. $0 fema_nfhl" >&2
  exit 1
fi
LAYER="$1"
OUT_DIR="${2:-data/silver}"

IN="data/bronze/bronze_${LAYER}.parquet"
OUT="${OUT_DIR}/silver_${LAYER}.parquet"
AOI_FILE="configs/_aoi.yaml"

[[ -f "$IN" ]]       || { echo "Input not found: $IN (run from the repo root)" >&2; exit 1; }
[[ -f "$AOI_FILE" ]] || { echo "AOI file not found: $AOI_FILE" >&2; exit 1; }
if [[ -e "$OUT" ]]; then
  echo "Output already exists: $OUT" >&2
  echo "Delete it first if you want to rebuild it (silver is rebuildable from bronze)." >&2
  exit 1
fi
mkdir -p "$OUT_DIR"

# ---- Read the AOI from configs/_aoi.yaml ----
# Takes the first number after each key, so comments on the line are ignored.
aoi_value() {
  awk -v key="$1" '$1 == key":" { print $2; exit }' "$AOI_FILE"
}
WEST=$(aoi_value west)
SOUTH=$(aoi_value south)
EAST=$(aoi_value east)
NORTH=$(aoi_value north)

for v in "$WEST" "$SOUTH" "$EAST" "$NORTH"; do
  [[ -n "$v" ]] || { echo "Could not read west/south/east/north from $AOI_FILE" >&2; exit 1; }
done
echo "AOI: west=$WEST south=$SOUTH east=$EAST north=$NORTH"

# Windowed-query box: 0.1 x 0.1 degrees at the center of the AOI
read -r WIN_W WIN_S WIN_E WIN_N < <(
  awk -v w="$WEST" -v s="$SOUTH" -v e="$EAST" -v n="$NORTH" 'BEGIN {
    cx = (w + e) / 2; cy = (s + n) / 2
    printf "%.4f %.4f %.4f %.4f\n", cx - 0.05, cy - 0.05, cx + 0.05, cy + 0.05
  }'
)

# Run one query and print just the value (no headers, no box)
q() {
  duckdb -noheader -list -c "LOAD spatial; $1"
}

duckdb -c "INSTALL spatial;" > /dev/null   # no-op if already installed

# ---- 1. Find the geometry column and any bbox-style columns ----
GEOM=$(q "SELECT column_name FROM (DESCRIBE SELECT * FROM read_parquet('$IN'))
          WHERE column_type LIKE 'GEOMETRY%' LIMIT 1;")
[[ -n "$GEOM" ]] || { echo "No geometry column found in $IN" >&2; exit 1; }

BBOX_COLS=$(q "SELECT string_agg('\"' || column_name || '\"', ', ')
               FROM (DESCRIBE SELECT * FROM read_parquet('$IN'))
               WHERE column_type LIKE 'STRUCT%' AND lower(column_name) LIKE '%bbox';")

echo "Geometry column: $GEOM"
echo "Existing bbox column(s) to replace: ${BBOX_COLS:-none}"

# ---- 2. Read the source CRS and decide whether to transform ----
SRC_CRS=$(q "SELECT ST_CRS(\"$GEOM\") FROM read_parquet('$IN') LIMIT 1;")
[[ -n "$SRC_CRS" ]] || { echo "No CRS stored in $IN; check crs.native in its config" >&2; exit 1; }

if [[ "$SRC_CRS" == "EPSG:4326" || "$SRC_CRS" == "OGC:CRS84" ]]; then
  GEOM_EXPR="\"$GEOM\""
  BRONZE_WINDOW="ST_MakeEnvelope($WIN_W, $WIN_S, $WIN_E, $WIN_N)"
  echo "Source CRS: $SRC_CRS (already 4326, no transform)"
else
  GEOM_EXPR="ST_Transform(\"$GEOM\", '$TARGET_CRS', always_xy := true)"
  BRONZE_WINDOW="ST_Transform(ST_MakeEnvelope($WIN_W, $WIN_S, $WIN_E, $WIN_N), '$TARGET_CRS', '$SRC_CRS', always_xy := true)"
  echo "Source CRS: $SRC_CRS (transforming to $TARGET_CRS)"
fi

EXCLUDE_LIST="\"$GEOM\""
[[ -n "$BBOX_COLS" ]] && EXCLUDE_LIST="$EXCLUDE_LIST, $BBOX_COLS"

# ---- 3 and 4. Write the sorted silver file ----
# The inner query converts the geometry once; everything outside it
# uses the 4326 geometry.
echo "Writing $OUT ..."
duckdb -c "
LOAD spatial;
COPY (
  SELECT
    *,
    struct_pack(
      xmin := ST_XMin(geometry),
      ymin := ST_YMin(geometry),
      xmax := ST_XMax(geometry),
      ymax := ST_YMax(geometry)
    ) AS bbox
  FROM (
    SELECT
      * EXCLUDE ($EXCLUDE_LIST),
      $GEOM_EXPR AS geometry
    FROM read_parquet('$IN')
  )
  ORDER BY ST_Hilbert(
    geometry,
    {min_x: $WEST, min_y: $SOUTH, max_x: $EAST, max_y: $NORTH}::BOX_2D
  )
) TO '$OUT'
  (FORMAT PARQUET, COMPRESSION $COMPRESSION, ROW_GROUP_SIZE $ROW_GROUP_SIZE);
"

# ---- 5. Checks ----
echo
echo "== Row counts (must match) =="
duckdb -c "SELECT
  (SELECT count(*) FROM read_parquet('$IN'))  AS bronze_rows,
  (SELECT count(*) FROM read_parquet('$OUT')) AS silver_rows;"

echo "== File sizes =="
ls -lh "$IN" "$OUT"

echo
echo "== Windowed query: $WIN_W, $WIN_S to $WIN_E, $WIN_N (bronze first, then silver) =="
# .timer is a DuckDB dot command, so this part runs on stdin, not with -c
duckdb <<EOF
LOAD spatial;
SET enable_progress_bar = false;
.timer on
SELECT count(*) AS bronze_count FROM read_parquet('$IN')
WHERE ST_Intersects("$GEOM", $BRONZE_WINDOW);
SELECT count(*) AS silver_count FROM read_parquet('$OUT')
WHERE bbox.xmin <= $WIN_E AND bbox.xmax >= $WIN_W
  AND bbox.ymin <= $WIN_N AND bbox.ymax >= $WIN_S
  AND ST_Intersects(geometry, ST_MakeEnvelope($WIN_W, $WIN_S, $WIN_E, $WIN_N));
EOF
