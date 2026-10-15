#!/bin/sh
set -e

SCRATCH="${TMPDIR:-/tmp}"
XLSX="$SCRATCH/wrc_download_20260415.xlsx"

# Remote xlsx reads are unreliable -- download locally first, then read.
curl -L -o "$XLSX" \
  "https://wildfirerisk.org/wp-content/uploads/2026/04/wrc_download_20260415.xlsx"

duckdb -c "
INSTALL excel; LOAD excel;
COPY (
  SELECT *
  FROM read_xlsx('$XLSX', sheet='Counties')
  WHERE GEOID IN ('48201','48039','48071','48157','48167','48291','48339','48473')
) TO 'data/bronze/bronze_usfs_wildfire.parquet'
  (FORMAT PARQUET, COMPRESSION zstd);
"

duckdb -c "SELECT count(*) AS rows FROM read_parquet('data/bronze/bronze_usfs_wildfire.parquet');"
