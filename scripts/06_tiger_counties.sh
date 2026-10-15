#!/bin/sh
set -e

ogr2ogr -f Parquet data/bronze/bronze_tiger_counties.parquet \
  /vsizip//vsicurl/https://www2.census.gov/geo/tiger/TIGER2020/COUNTY/tl_2020_us_county.zip tl_2020_us_county \
  -where "GEOID IN ('48201','48039','48071','48157','48167','48291','48339','48473')" \
  -lco COMPRESSION=ZSTD

duckdb -c "SELECT count(*) AS rows FROM read_parquet('data/bronze/bronze_tiger_counties.parquet');"
