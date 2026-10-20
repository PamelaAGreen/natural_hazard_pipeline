#!/bin/sh
set -e

ogr2ogr -f Parquet data/bronze/bronze_census_tracts.parquet \
  /vsizip//vsicurl/https://www2.census.gov/geo/tiger/TIGER2020/TRACT/tl_2020_48_tract.zip tl_2020_48_tract \
  -where "COUNTYFP = '201'" \
  -lco COMPRESSION=ZSTD

duckdb -c "SELECT count(*) AS rows FROM read_parquet('data/bronze/bronze_census_tracts.parquet');"
