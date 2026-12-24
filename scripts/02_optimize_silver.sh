#!/usr/bin/env bash
# 02_optimize_silver.sh
# ======================
# Write the optimized silver copy of one bronze vector layer, then prove
# the improvement. Script version of the 02-write-optimal-geoparquet
# skill, for running without the agent.
#
# What it does:
#   1. Finds the geometry column and any existing bbox-style column
#   2. Reads the source CRS from the file; transforms to EPSG:4326 only
#      if the data isn't already in it. Polygon layers (every geometry is
#      POLYGON or MULTIPOLYGON) are also repaired with
#      ST_Multi(ST_CollectionExtract(ST_MakeValid(geom), 3)), so invalid
#      polygons are fixed and every row is a MULTIPOLYGON
#   3. Sorts rows on a Hilbert curve over the AOI from configs/_aoi.yaml
#   4. Applies the skill's bbox rule (below) and writes ZSTD Parquet with
#      100,000-row row groups (the values on cards/02-card-geoparquet.md)
#   5. Writes to <output>.tmp first and moves it into place only when its
#      row count matches bronze (and, for polygon layers, no invalid
#      geometry is left); otherwise it exits with an error and leaves
#      any existing silver file untouched
#   6. Checks: file sizes and a timed windowed query on bronze vs silver
#
# Rows that share an ID: if the layer's config has silver:
# merge_duplicates_on: <column>, rows sharing that column's value are
# merged into one geometry (ST_Union_Agg) before step 2, but only if all
# their other columns (bbox columns aside) are identical; if they differ
# the script stops with the IDs and leaves silver untouched. It prints
# how many IDs were merged. Silver then has fewer rows than bronze, by
# exactly the number of extra rows folded.
#
# Tables (no geometry column in bronze): the layer's config must have a
# silver: section with cast ("column:TYPE,...") and sort ("col,col,...").
# Those columns are CAST (a bad value fails loudly), rows are sorted by
# the sort columns, and the file is written with the same ZSTD and row
# group settings. No Hilbert sort, bbox, CRS or windowed query. Steps 5
# (temp file, row check) and the size check apply as for vector layers.
#
# bbox rule (same as the skill):
#   - Transform needed: drop any existing bbox column, rebuild bbox in 4326.
#   - No transform, one existing bbox column: if no row's bbox falls
#     short of its geometry (outward-rounded), keep the values and name
#     the column bbox; otherwise rebuild it as doubles.
#   - No transform, more than one bbox column: stop with an error.
#
# Usage (run from the repo root, with duckdb on your PATH):
#   scripts/02_optimize_silver.sh [--force] [--if-changed] <layer> [output_dir]
#
#   --force        Overwrite an existing silver file.
#   --if-changed   Skip (exit 0) when the silver file exists and the
#                  bronze file is not newer than it.
#
# Examples:
#   scripts/02_optimize_silver.sh fema_nfhl
#   scripts/02_optimize_silver.sh usace_nsi_structures cold_test
#   scripts/02_optimize_silver.sh --force --if-changed census_tracts
#   scripts/02_optimize_silver.sh --force --if-changed census_cb_cousub   (by hand, not in the nightly)
#
# <layer> is the bronze name without the prefix and extension:
#   data/bronze/bronze_fema_nfhl.parquet  ->  fema_nfhl
# Output: <output_dir>/silver_<layer>.parquet (default dir: data/silver)
#
# Differences from the skill:
#   - The source CRS comes from the file's own metadata, not from the
#     source config. Check it against crs.native in configs/ if unsure.
#   - A geometry column with another name (e.g. Shape) is renamed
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
FORCE=0
IF_CHANGED=0
while [[ $# -gt 0 && "$1" == --* ]]; do
  case "$1" in
    --force)      FORCE=1 ;;
    --if-changed) IF_CHANGED=1 ;;
    *) echo "Unknown option: $1" >&2; exit 1 ;;
  esac
  shift
done
if [[ $# -lt 1 ]]; then
  echo "Usage: $0 [--force] [--if-changed] <layer> [output_dir]   e.g. $0 fema_nfhl" >&2
  exit 1
fi
LAYER="$1"
OUT_DIR="${2:-data/silver}"

IN="data/bronze/bronze_${LAYER}.parquet"
OUT="${OUT_DIR}/silver_${LAYER}.parquet"
TMP_OUT="${OUT}.tmp"
MERGE_TMP="${OUT}.merge.tmp"
AOI_FILE="configs/_aoi.yaml"

[[ -f "$IN" ]]       || { echo "Input not found: $IN (run from the repo root)" >&2; exit 1; }
[[ -f "$AOI_FILE" ]] || { echo "AOI file not found: $AOI_FILE" >&2; exit 1; }
if [[ -e "$OUT" && $IF_CHANGED -eq 1 && ! "$IN" -nt "$OUT" ]]; then
  echo "$OUT is up to date with $IN (bronze not newer), skipped"
  exit 0
fi
if [[ -e "$OUT" && $FORCE -eq 0 ]]; then
  echo "Output already exists: $OUT" >&2
  echo "Use --force to rebuild it (silver is rebuildable from bronze)." >&2
  exit 1
fi
if [[ -e "$TMP_OUT" ]]; then
  echo "Temp file already exists: $TMP_OUT, probably from a run that was killed." >&2
  echo "Look at it, then delete it and run again." >&2
  exit 1
fi
mkdir -p "$OUT_DIR"
# Remove this run's partial temp file if anything below fails
trap 'rm -f "$TMP_OUT" "$MERGE_TMP"' EXIT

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

# ---- 5 (shared). Row counts must match before the file is moved into place ----
check_and_move() {
  local bronze_rows silver_rows label=bronze_rows
  # after a merge, IN is the merged temp file, so this is not the bronze count
  [[ -z "${MERGE_ON:-}" ]] || label=rows_after_merge
  bronze_rows=$(duckdb -noheader -list -c "SELECT count(*) FROM read_parquet('$IN');")
  silver_rows=$(duckdb -noheader -list -c "SELECT count(*) FROM read_parquet('$TMP_OUT');")
  echo
  echo "== Row counts (must match) =="
  echo "${label}=$bronze_rows  silver_rows=$silver_rows"
  if [[ "$bronze_rows" != "$silver_rows" ]]; then
    echo "Row counts differ; $OUT was not replaced." >&2
    exit 1
  fi
  mv -f "$TMP_OUT" "$OUT"
  echo "Wrote $OUT"
}

# ---- Reading a config (same reader as 01_ingest_bronze.sh) ----
# cfg_value <config> <section> <key>; inline comments and surrounding
# double quotes are removed
cfg_value() {
  awk -v sec="$2" -v key="$3" '
    function trim(s) { gsub(/^[ \t]+|[ \t]+$/, "", s); return s }
    function indent(s) { match(s, /^ */); return RLENGTH }
    /^[^ \t#]/ { cur = $0; sub(/:.*/, "", cur) }
    {
      ind = indent($0)
      if ((sec == "" && ind == 0) || (sec != "" && cur == sec && ind == 2)) {
        line = trim($0)
        if (index(line, key ":") == 1) {
          val = substr(line, length(key) + 2)
          sub(/[ \t]+#.*$/, "", val)
          val = trim(val)
          if (val ~ /^".*"$/) val = substr(val, 2, length(val) - 2)
          print val; exit
        }
      }
    }
  ' "$1"
}

# ---- 1. Find the geometry column and any bbox-style columns ----
GEOM=$(q "SELECT column_name FROM (DESCRIBE SELECT * FROM read_parquet('$IN'))
          WHERE column_type LIKE 'GEOMETRY%' LIMIT 1;")

# ---- Tables: no geometry, so cast and sort from the config's silver: ----
if [[ -z "$GEOM" ]]; then
  CFG=""
  for c in configs/[0-9]*.yaml; do
    if [[ "$(cfg_value "$c" "" name)" == "$LAYER" ]]; then CFG="$c"; break; fi
  done
  [[ -n "$CFG" ]] || { echo "No geometry column in $IN and no config with name: $LAYER" >&2; exit 1; }
  CAST=$(cfg_value "$CFG" silver cast)
  SORT=$(cfg_value "$CFG" silver sort)
  if [[ -z "$CAST" || -z "$SORT" ]]; then
    echo "No geometry column in $IN, and $CFG has no silver.cast and silver.sort." >&2
    echo "Add them to the config to build silver for this table." >&2
    exit 1
  fi
  echo "Table (no geometry): $CFG"

  # "value:DOUBLE,time:DATE" -> CAST("value" AS DOUBLE) AS "value", ...
  REPLACE_LIST=""
  for pair in ${CAST//,/ }; do
    [[ "$pair" =~ ^[A-Za-z_][A-Za-z0-9_]*:[A-Z][A-Z0-9_]*$ ]] || { echo "Bad silver.cast entry in $CFG: $pair" >&2; exit 1; }
    REPLACE_LIST="${REPLACE_LIST:+$REPLACE_LIST, }CAST(\"${pair%%:*}\" AS ${pair#*:}) AS \"${pair%%:*}\""
  done
  ORDER_LIST=""
  for col in ${SORT//,/ }; do
    [[ "$col" =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]] || { echo "Bad silver.sort column in $CFG: $col" >&2; exit 1; }
    ORDER_LIST="${ORDER_LIST:+$ORDER_LIST, }\"$col\""
  done
  echo "Cast: $CAST"
  echo "Sort: $SORT"

  echo "Writing $TMP_OUT ..."
  duckdb -c "
COPY (
  SELECT * REPLACE ($REPLACE_LIST)
  FROM read_parquet('$IN')
  ORDER BY $ORDER_LIST
) TO '$TMP_OUT'
  (FORMAT PARQUET, COMPRESSION $COMPRESSION, ROW_GROUP_SIZE $ROW_GROUP_SIZE);
"
  check_and_move
  echo
  echo "== File sizes =="
  ls -lh "$IN" "$OUT"
  exit 0
fi

# ---- Merge rows that share an ID (silver.merge_duplicates_on in the config) ----
MERGE_ON=""
MERGE_CFG=""
for c in configs/[0-9]*.yaml; do
  if [[ "$(cfg_value "$c" "" name)" == "$LAYER" ]]; then
    MERGE_CFG="$c"
    MERGE_ON=$(cfg_value "$c" silver merge_duplicates_on)
    break
  fi
done
ORIG_IN="$IN"
if [[ -n "$MERGE_ON" ]]; then
  [[ "$MERGE_ON" =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]] || { echo "Bad silver.merge_duplicates_on in $MERGE_CFG: $MERGE_ON" >&2; exit 1; }
  OTHER_COLS=$(q "SELECT string_agg('\"' || column_name || '\"', ', ')
                  FROM (DESCRIBE SELECT * FROM read_parquet('$IN'))
                  WHERE column_name <> '$GEOM'
                    AND NOT (column_type LIKE 'STRUCT%' AND lower(column_name) LIKE '%bbox');")
  [[ "$OTHER_COLS" == *"\"$MERGE_ON\""* ]] || { echo "$MERGE_CFG: $MERGE_ON is not a column of $IN" >&2; exit 1; }
  # Rows sharing the ID must match on every other column: group by all of
  # them, and an ID that still lands in more than one group differs
  CONFLICTS=$(q "WITH m AS (SELECT $OTHER_COLS, count(*) AS n FROM read_parquet('$IN') GROUP BY ALL)
                 SELECT coalesce(string_agg(DISTINCT \"$MERGE_ON\"::VARCHAR, ', '), '')
                 FROM (SELECT \"$MERGE_ON\" FROM m GROUP BY 1 HAVING count(*) > 1);")
  [[ -z "$CONFLICTS" ]] || { echo "Rows sharing $MERGE_ON differ in other columns: $CONFLICTS. Not merged; $OUT was not replaced." >&2; exit 1; }
  read -r MERGED_IDS EXTRA_ROWS < <(q "WITH m AS (SELECT $OTHER_COLS, count(*) AS n FROM read_parquet('$IN') GROUP BY ALL)
      SELECT count(*) FILTER (WHERE n > 1), coalesce(sum(n - 1), 0) FROM m;" | tr '|' ' ')
  BRONZE_ROWS=$(q "SELECT count(*) FROM read_parquet('$IN');")
  # Single rows keep their geometry as delivered; only groups of two or
  # more are made valid and unioned
  duckdb -c "LOAD spatial;
    COPY (
      SELECT $OTHER_COLS,
             CASE WHEN count(*) > 1 THEN ST_Union_Agg(ST_MakeValid(\"$GEOM\"))
                  ELSE any_value(\"$GEOM\") END AS \"$GEOM\"
      FROM read_parquet('$IN') GROUP BY ALL
    ) TO '$MERGE_TMP' (FORMAT PARQUET, COMPRESSION $COMPRESSION);"
  MERGED_ROWS=$(q "SELECT count(*) FROM read_parquet('$MERGE_TMP');")
  echo "Merged $MERGED_IDS $MERGE_ON values (folded $EXTRA_ROWS extra rows): bronze_rows=$BRONZE_ROWS  rows_after_merge=$MERGED_ROWS"
  [[ "$MERGED_ROWS" -eq $((BRONZE_ROWS - EXTRA_ROWS)) ]] \
    || { echo "Merge row arithmetic is off: $BRONZE_ROWS - $EXTRA_ROWS != $MERGED_ROWS; $OUT was not replaced." >&2; exit 1; }
  IN="$MERGE_TMP"
fi

BBOX_COLS=$(q "SELECT coalesce(string_agg('\"' || column_name || '\"', ', '), '')
               FROM (DESCRIBE SELECT * FROM read_parquet('$IN'))
               WHERE column_type LIKE 'STRUCT%' AND lower(column_name) LIKE '%bbox';")
BBOX_COUNT=$(q "SELECT count(*) FROM (DESCRIBE SELECT * FROM read_parquet('$IN'))
                WHERE column_type LIKE 'STRUCT%' AND lower(column_name) LIKE '%bbox';")

echo "Geometry column: $GEOM"
echo "Existing bbox column(s): ${BBOX_COLS:-none}"

# ---- Polygon layers: repair geometry so it is valid and stays (multi)polygon ----
read -r NON_POLY BRONZE_INVALID < <(q "SELECT
    count(*) FILTER (WHERE ST_GeometryType(\"$GEOM\")::VARCHAR NOT IN ('POLYGON', 'MULTIPOLYGON')),
    count(*) FILTER (WHERE NOT ST_IsValid(\"$GEOM\"))
  FROM read_parquet('$IN');" | tr '|' ' ')
REPAIR=0
if [[ "$NON_POLY" -eq 0 ]]; then
  REPAIR=1
  echo "Polygon layer: repairing geometry ($BRONZE_INVALID invalid in bronze)"
fi
# repair_expr <geometry expression>: wrapped in the repair for polygon
# layers, unchanged otherwise
repair_expr() {
  if [[ $REPAIR -eq 1 ]]; then
    echo "ST_Multi(ST_CollectionExtract(ST_MakeValid($1), 3))"
  else
    echo "$1"
  fi
}

# ---- 2. Read the source CRS and decide whether to transform ----
SRC_CRS=$(q "SELECT ST_CRS(\"$GEOM\") FROM read_parquet('$IN') LIMIT 1;")
[[ -n "$SRC_CRS" ]] || { echo "No CRS stored in $IN; check crs.native in its config" >&2; exit 1; }

HILBERT_BOX="{min_x: $WEST, min_y: $SOUTH, max_x: $EAST, max_y: $NORTH}::BOX_2D"

if [[ "$SRC_CRS" == "EPSG:4326" || "$SRC_CRS" == "OGC:CRS84" ]]; then
  BRONZE_WINDOW="ST_MakeEnvelope($WIN_W, $WIN_S, $WIN_E, $WIN_N)"
  echo "Source CRS: $SRC_CRS (already 4326, no transform)"

  # ---- bbox rule, no transform ----
  [[ "$BBOX_COUNT" -le 1 ]] || { echo "More than one bbox column ($BBOX_COLS); decide which to keep, then rerun." >&2; exit 1; }
  BBOX_COL="${BBOX_COLS//\"/}"
  KEEP_BBOX=0
  if [[ -n "$BBOX_COL" ]]; then
    SHORT=$(q "SELECT count(*) FILTER (WHERE b.xmin > ST_XMin(g) OR b.xmax < ST_XMax(g)
                                         OR b.ymin > ST_YMin(g) OR b.ymax < ST_YMax(g))
               FROM (SELECT \"$BBOX_COL\" AS b, \"$GEOM\" AS g FROM read_parquet('$IN'));")
    echo "Rows whose $BBOX_COL falls short of the geometry: $SHORT"
    if [[ "$SHORT" -eq 0 ]]; then KEEP_BBOX=1; fi
  fi

  # Columns to drop and re-add at the end; a geometry not named
  # geometry is renamed, same as the transform case
  EXCLUDE_LIST=""
  ADDED=""
  if [[ "$GEOM" != "geometry" ]]; then
    EXCLUDE_LIST="\"$GEOM\""
    ADDED=", \"$GEOM\" AS geometry"
  fi
  if [[ $KEEP_BBOX -eq 1 ]]; then
    if [[ "$BBOX_COL" != "bbox" ]]; then
      EXCLUDE_LIST="${EXCLUDE_LIST:+$EXCLUDE_LIST, }\"$BBOX_COL\""
      ADDED="$ADDED, \"$BBOX_COL\" AS bbox"
    fi
    echo "bbox: keeping ${BBOX_COL} values${ADDED:+ (renamed where needed)}"
  else
    [[ -n "$BBOX_COL" ]] && EXCLUDE_LIST="${EXCLUDE_LIST:+$EXCLUDE_LIST, }\"$BBOX_COL\""
    ADDED="$ADDED, struct_pack(
      xmin := ST_XMin(\"$GEOM\"),
      ymin := ST_YMin(\"$GEOM\"),
      xmax := ST_XMax(\"$GEOM\"),
      ymax := ST_YMax(\"$GEOM\")
    ) AS bbox"
    echo "bbox: rebuilding as doubles"
  fi
  SELECT_LIST="*${EXCLUDE_LIST:+ EXCLUDE ($EXCLUDE_LIST)}${ADDED}"
  # Polygon layers are repaired in a subquery that keeps the column name,
  # so the bbox, rename and sort below all use the repaired geometry
  SOURCE="read_parquet('$IN')"
  if [[ $REPAIR -eq 1 ]]; then
    SOURCE="(SELECT * REPLACE ($(repair_expr "\"$GEOM\"") AS \"$GEOM\") FROM read_parquet('$IN'))"
  fi

  # ---- 3 and 4. Write the sorted silver file ----
  echo "Writing $TMP_OUT ..."
  duckdb -c "
LOAD spatial;
COPY (
  SELECT $SELECT_LIST
  FROM $SOURCE
  ORDER BY ST_Hilbert(\"$GEOM\", $HILBERT_BOX)
) TO '$TMP_OUT'
  (FORMAT PARQUET, COMPRESSION $COMPRESSION, ROW_GROUP_SIZE $ROW_GROUP_SIZE);
"
else
  GEOM_EXPR="ST_Transform(\"$GEOM\", '$SRC_CRS', '$TARGET_CRS', always_xy := true)"
  GEOM_EXPR=$(repair_expr "$GEOM_EXPR")
  BRONZE_WINDOW="ST_Transform(ST_MakeEnvelope($WIN_W, $WIN_S, $WIN_E, $WIN_N), '$TARGET_CRS', '$SRC_CRS', always_xy := true)"
  echo "Source CRS: $SRC_CRS (transforming to $TARGET_CRS)"
  echo "bbox: dropping ${BBOX_COLS:-none}, rebuilding in $TARGET_CRS"

  EXCLUDE_LIST="\"$GEOM\""
  [[ -n "$BBOX_COLS" ]] && EXCLUDE_LIST="$EXCLUDE_LIST, $BBOX_COLS"

  # ---- 3 and 4. Write the sorted silver file ----
  # The inner query converts the geometry once; everything outside it
  # uses the 4326 geometry.
  echo "Writing $TMP_OUT ..."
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
  ORDER BY ST_Hilbert(geometry, $HILBERT_BOX)
) TO '$TMP_OUT'
  (FORMAT PARQUET, COMPRESSION $COMPRESSION, ROW_GROUP_SIZE $ROW_GROUP_SIZE);
"
fi

# ---- 5. Polygon layers: no invalid geometry may be left ----
if [[ $REPAIR -eq 1 ]]; then
  read -r SILVER_INVALID SILVER_EMPTY < <(q "SELECT
      count(*) FILTER (WHERE NOT ST_IsValid(geometry)),
      count(*) FILTER (WHERE ST_IsEmpty(geometry))
    FROM read_parquet('$TMP_OUT');" | tr '|' ' ')
  echo
  echo "== Geometry repair (silver invalid must be 0) =="
  echo "bronze_invalid=$BRONZE_INVALID  silver_invalid=$SILVER_INVALID  silver_empty=$SILVER_EMPTY"
  if [[ "$SILVER_INVALID" -ne 0 ]]; then
    echo "Invalid geometry left after repair; $OUT was not replaced." >&2
    exit 1
  fi
fi

# ---- 5. Row counts must match before the file is moved into place ----
check_and_move
IN="$ORIG_IN"   # sizes and the windowed query compare against real bronze

# ---- 6. Checks ----
echo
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
