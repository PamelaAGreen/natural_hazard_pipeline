#!/bin/sh
set -e

duckdb -c "
LOAD ducklake; LOAD spatial;
ATTACH 'ducklake:data/catalog/groundwork.ducklake' AS lake (DATA_PATH 'data/lake/');
CREATE OR REPLACE TABLE lake.silver_overture_buildings AS
  SELECT * FROM read_parquet('data/silver/silver_overture_buildings.parquet');
"

duckdb -c "
LOAD ducklake; LOAD spatial;
ATTACH 'ducklake:data/catalog/groundwork.ducklake' AS lake (DATA_PATH 'data/lake/');
CREATE OR REPLACE TABLE lake.silver_hcad_parcels AS
  SELECT * FROM read_parquet('data/silver/silver_hcad_parcels.parquet');
"

duckdb -c "
LOAD ducklake; LOAD spatial;
ATTACH 'ducklake:data/catalog/groundwork.ducklake' AS lake (DATA_PATH 'data/lake/');
CREATE OR REPLACE TABLE lake.silver_fema_nfhl AS
  SELECT * FROM read_parquet('data/silver/silver_fema_nfhl.parquet');
"

duckdb -c "
LOAD ducklake; LOAD spatial;
ATTACH 'ducklake:data/catalog/groundwork.ducklake' AS lake (DATA_PATH 'data/lake/');
CREATE OR REPLACE TABLE lake.silver_census_tracts AS
  SELECT * FROM read_parquet('data/silver/silver_census_tracts.parquet');
"

duckdb -c "
LOAD ducklake; LOAD spatial;
ATTACH 'ducklake:data/catalog/groundwork.ducklake' AS lake (DATA_PATH 'data/lake/');
CREATE OR REPLACE TABLE lake.silver_tiger_counties AS
  SELECT * FROM read_parquet('data/silver/silver_tiger_counties.parquet');
"
