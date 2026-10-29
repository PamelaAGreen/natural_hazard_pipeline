#!/usr/bin/env bash
# lake.sh
# ========
# Open an interactive DuckDB session in the terminal with the DuckLake
# catalog attached and the CRS settings from configs/_aoi.yaml loaded.
# Terminal version of lake_ui.sh.
#
# Usage (run from the repo root, with duckdb on your PATH):
#   scripts/lake.sh
#
# The CRS settings are available two ways, so the same queries work here
# and in the UI:
#   As functions (also work in the UI):
#     ST_Transform(geometry, silver_crs(), measure_crs(), always_xy := true)
#   As variables (this terminal session only):
#     ST_Transform(geometry, getvariable('silver_crs'), getvariable('measure_crs'), always_xy := true)
#
# Example, once the session opens:
#   SELECT count(*) FROM lake.silver_census_tracts;
#
# To quit: type .quit (or press Ctrl+D).

set -euo pipefail

AOI_FILE="configs/_aoi.yaml"
CATALOG="data/catalog/groundwork.ducklake"
LAKE_DATA="data/lake/"

[[ -f "$AOI_FILE" ]] || { echo "Not found: $AOI_FILE (run from the repo root)" >&2; exit 1; }
[[ -f "$CATALOG" ]]  || { echo "Not found: $CATALOG (set up the lake first)" >&2; exit 1; }

# Read one value from configs/_aoi.yaml (ignores comments after the value)
aoi_value() {
  awk -v key="$1" '$1 == key":" { print $2; exit }' "$AOI_FILE"
}
SILVER_CRS=$(aoi_value silver_crs)
MEASURE_CRS=$(aoi_value measure_crs)

[[ -n "$SILVER_CRS" ]]  || { echo "silver_crs not found in $AOI_FILE" >&2; exit 1; }
[[ -n "$MEASURE_CRS" ]] || { echo "measure_crs not found in $AOI_FILE" >&2; exit 1; }

echo "silver_crs  = $SILVER_CRS"
echo "measure_crs = $MEASURE_CRS"
echo "Tables: SHOW TABLES FROM lake;    Quit: .quit"
echo

duckdb -cmd "
LOAD ducklake; LOAD spatial;
ATTACH 'ducklake:${CATALOG}' AS lake (DATA_PATH '${LAKE_DATA}');
CREATE OR REPLACE MACRO silver_crs() AS '${SILVER_CRS}';
CREATE OR REPLACE MACRO measure_crs() AS '${MEASURE_CRS}';
SET VARIABLE silver_crs = '${SILVER_CRS}';
SET VARIABLE measure_crs = '${MEASURE_CRS}';
"
