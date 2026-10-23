#!/usr/bin/env bash
# 01_ingest_bronze.sh
# ====================
# Explore a remote GeoParquet dataset and pull the slice inside the AOI
# into data/bronze/, with a logged row count. Script version of the
# DuckDB steps for landing remote GeoParquet (Overture Maps and similar).
#
# Scope: remote GeoParquet that has a bbox column (xmin, ymin, xmax,
# ymax), such as Overture Maps on S3. Sources that need ogr2ogr, curl or
# an API (HCAD, FEMA, NSI, USGS, MRLC) are landed with their configs and
# the 01-run-a-pipeline skill instead.
#
# Usage (run from the repo root, with duckdb on your PATH):
#
#   scripts/01_ingest_bronze.sh themes
#       List the theme/type folders in the Overture release.
#
#   scripts/01_ingest_bronze.sh describe <source>
#       List the columns and their types.
#
#   scripts/01_ingest_bronze.sh preview <source>
#       Show the first 5 rows.
#
#   scripts/01_ingest_bronze.sh pull <source> <layer>
#       Write every column for features inside the AOI to
#       data/bronze/bronze_<layer>.parquet and log the row count.
#
# <source> is either an Overture theme/type, for example
#   buildings/building
#   places/place
# or a full path to any remote GeoParquet, for example
#   's3://overturemaps-us-west-2/release/2026-08-19.0/theme=places/type=place/*'
# (put a full path in single quotes so the shell leaves the * alone).
#
# Examples:
#   scripts/01_ingest_bronze.sh themes
#   scripts/01_ingest_bronze.sh describe places/place
#   scripts/01_ingest_bronze.sh pull places/place overture_places
#
# Settings you can change without editing the script:
#   OVERTURE_RELEASE   Overture release to read (default below). New
#                      releases are listed at docs.overturemaps.org.
#   S3_REGION          Region of the S3 bucket (Overture: us-west-2).
#   e.g. OVERTURE_RELEASE=2026-09-17.0 scripts/01_ingest_bronze.sh themes
#
# The AOI is read from configs/_aoi.yaml. A feature is kept when its whole
# bbox lies inside the AOI, the same filter as configs/01_overture_buildings.yaml.

set -euo pipefail

# ---- Settings ----
OVERTURE_RELEASE="${OVERTURE_RELEASE:-2026-08-19.0}"
S3_REGION="${S3_REGION:-us-west-2}"
OVERTURE_BASE="s3://overturemaps-us-west-2/release/${OVERTURE_RELEASE}"
AOI_FILE="configs/_aoi.yaml"
BRONZE_DIR="data/bronze"
LOG_FILE="${BRONZE_DIR}/ingest_bronze.log"

# DuckDB setup run before every query: spatial for geometry, httpfs for S3
SETUP="INSTALL spatial; LOAD spatial; INSTALL httpfs; LOAD httpfs; SET s3_region = '${S3_REGION}';"

usage() {
  sed -n '13,44p' "$0" >&2   # print the Usage section from the header above
  exit 1
}

# Turn "theme/type" into a full Overture path; leave full paths unchanged
resolve_source() {
  local src="$1"
  if [[ "$src" == s3://* || "$src" == http*://* ]]; then
    echo "$src"
  elif [[ "$src" == */* ]]; then
    local theme="${src%%/*}"
    local type="${src#*/}"
    echo "${OVERTURE_BASE}/theme=${theme}/type=${type}/*"
  else
    echo "Source must be theme/type (e.g. places/place) or a full path: $src" >&2
    exit 1
  fi
}

# Read one AOI value from configs/_aoi.yaml
aoi_value() {
  awk -v key="$1" '$1 == key":" { print $2; exit }' "$AOI_FILE"
}

[[ $# -ge 1 ]] || usage
COMMAND="$1"

case "$COMMAND" in

  themes)
    # Each Overture file sits at release/theme=.../type=.../file.parquet,
    # so three * levels reach the files; keep just the theme/type part.
    duckdb -c "$SETUP
      SELECT DISTINCT regexp_extract(file, 'theme=[^/]+/type=[^/]+') AS theme_type
      FROM glob('${OVERTURE_BASE}/*/*/*')
      ORDER BY theme_type;"
    ;;

  describe)
    [[ $# -eq 2 ]] || usage
    SOURCE=$(resolve_source "$2")
    duckdb -c "$SETUP
      DESCRIBE SELECT * FROM read_parquet('${SOURCE}');"
    ;;

  preview)
    [[ $# -eq 2 ]] || usage
    SOURCE=$(resolve_source "$2")
    duckdb -c "$SETUP
      SELECT * FROM read_parquet('${SOURCE}') LIMIT 5;"
    ;;

  pull)
    [[ $# -eq 3 ]] || usage
    SOURCE=$(resolve_source "$2")
    LAYER="$3"
    OUT="${BRONZE_DIR}/bronze_${LAYER}.parquet"

    [[ -f "$AOI_FILE" ]] || { echo "AOI file not found: $AOI_FILE (run from the repo root)" >&2; exit 1; }
    if [[ -e "$OUT" ]]; then
      echo "Output already exists: $OUT" >&2
      echo "Move or delete it first if you want to land it again." >&2
      exit 1
    fi

    WEST=$(aoi_value west)
    SOUTH=$(aoi_value south)
    EAST=$(aoi_value east)
    NORTH=$(aoi_value north)
    for v in "$WEST" "$SOUTH" "$EAST" "$NORTH"; do
      [[ -n "$v" ]] || { echo "Could not read west/south/east/north from $AOI_FILE" >&2; exit 1; }
    done

    mkdir -p "$BRONZE_DIR"
    echo "Source: $SOURCE"
    echo "AOI:    west=$WEST south=$SOUTH east=$EAST north=$NORTH"
    echo "Output: $OUT"

    # Bronze is raw: every column, no reprojection. The bbox filter lets
    # DuckDB skip the parts of the remote files outside the AOI.
    duckdb -c "$SETUP
      COPY (
        SELECT *
        FROM read_parquet('${SOURCE}', hive_partitioning = true)
        WHERE bbox.xmin > ${WEST}  AND bbox.xmax < ${EAST}
          AND bbox.ymin > ${SOUTH} AND bbox.ymax < ${NORTH}
      ) TO '${OUT}' (FORMAT parquet, COMPRESSION zstd);"

    # Count the rows in the new file and append the result to the log
    ROWS=$(duckdb -noheader -list -c "SELECT count(*) FROM read_parquet('${OUT}');")
    echo "$(date '+%Y-%m-%d %H:%M:%S')  ${LAYER}  rows=${ROWS}  source=${SOURCE}" | tee -a "$LOG_FILE"
    echo "Logged to $LOG_FILE"
    ;;

  *)
    usage
    ;;
esac
