#!/bin/sh
set -e

SCRATCH="${TMPDIR:-/tmp}"
ZIP="$SCRATCH/fema_nfhl_48201C.zip"

# msc.fema.gov redirects through a query-string URL that breaks vsicurl+vsizip
# parsing, and the downstream hazards.fema.gov hop is occasionally moody
# (connection reset) -- download locally first, then convert.
curl -sSfL --retry 3 --retry-delay 10 --retry-all-errors --max-time 300 -o "$ZIP" \
  "https://msc.fema.gov/portal/downloadProduct?productID=NFHL_48201C"

ogr2ogr -f Parquet data/bronze/bronze_fema_nfhl.parquet \
  /vsizip/"$ZIP" S_Fld_Haz_Ar \
  -lco COMPRESSION=ZSTD

duckdb -c "SELECT count(*) AS rows FROM read_parquet('data/bronze/bronze_fema_nfhl.parquet');"
