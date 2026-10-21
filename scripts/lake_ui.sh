#!/usr/bin/env bash
# lake_ui.sh
# ===========
# Open the DuckDB UI with the DuckLake catalog attached, and make the
# CRS settings from configs/_aoi.yaml available to UI queries.
#
# Usage (run from the repo root, with duckdb on your PATH):
#   scripts/lake_ui.sh
#
# In the UI, use the CRS settings as functions:
#   ST_Transform(geometry, silver_crs(), measure_crs(), always_xy := true)
#
# Why functions and not variables: the UI runs queries on its own
# connection, and SET VARIABLE values belong to a single connection, so
# variables set here never reach the UI. Macros (small named functions)
# are stored in the database itself, so every connection, including the
# UI's, can use them. If they ever don't show up in the UI, the script
# also prints SET VARIABLE lines you can paste into a notebook cell
# instead, for use with getvariable('silver_crs').
#
# To quit: close the browser tab, then type .quit in this terminal.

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
echo
echo "In the UI:  ST_Transform(geometry, silver_crs(), measure_crs(), always_xy := true)"
echo
echo "Fallback, if silver_crs() isn't found in the UI: run this in a notebook cell"
echo "  SET VARIABLE silver_crs = '$SILVER_CRS';"
echo "  SET VARIABLE measure_crs = '$MEASURE_CRS';"
echo "and use getvariable('silver_crs') and getvariable('measure_crs') instead."
echo

duckdb -cmd "
LOAD ui; LOAD ducklake; LOAD spatial;
ATTACH 'ducklake:${CATALOG}' AS lake (DATA_PATH '${LAKE_DATA}');
CREATE OR REPLACE MACRO silver_crs() AS '${SILVER_CRS}';
CREATE OR REPLACE MACRO measure_crs() AS '${MEASURE_CRS}';
CALL start_ui();
"
