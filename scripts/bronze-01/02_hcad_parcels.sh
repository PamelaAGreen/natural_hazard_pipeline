#!/bin/sh
set -e

SCRATCH="${TMPDIR:-/tmp}"
ZIP="$SCRATCH/hcad_parcels.zip"

# download.hcad.org mishandles HTTP range requests, so /vsicurl/ streaming
# into vsizip fails to find the zip's central directory -- download locally
# first, then convert. The zip holds a File Geodatabase (not a shapefile)
# at Parcels/Parcels.gdb.
curl -L --max-time 1800 -o "$ZIP" \
  "https://download.hcad.org/data/GIS/Parcels.zip"

ogr2ogr -f Parquet data/bronze/bronze_hcad_parcels.parquet \
  /vsizip/"$ZIP"/Parcels/Parcels.gdb Parcels \
  -lco COMPRESSION=ZSTD

duckdb -c "SELECT count(*) AS rows FROM read_parquet('data/bronze/bronze_hcad_parcels.parquet');"
