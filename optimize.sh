#!/bin/sh
set -e

# Overture buildings: EPSG:4326, no transform (saved script, unchanged)
./scripts/silver-01/write_silver_overture_buildings.sh

# HCAD parcels: EPSG:2278 -> EPSG:4326 (source geometry column is Shape; silver names it geometry)
duckdb -c "
INSTALL spatial; LOAD spatial;
COPY (
  WITH t AS (
    SELECT
      * EXCLUDE (Shape),
      ST_Multi(ST_CollectionExtract(ST_MakeValid(ST_Transform(Shape, 'EPSG:2278', 'EPSG:4326', always_xy := true)), 3)) AS geometry
    FROM read_parquet('data/bronze/bronze_hcad_parcels.parquet')
  )
  SELECT
    *,
    struct_pack(
      xmin := ST_XMin(geometry),
      ymin := ST_YMin(geometry),
      xmax := ST_XMax(geometry),
      ymax := ST_YMax(geometry)
    ) AS bbox
  FROM t
  ORDER BY ST_Hilbert(
    geometry,
    {min_x: -95.96, min_y: 29.49, max_x: -94.91, max_y: 30.17}::BOX_2D
  )
) TO 'data/silver/silver_hcad_parcels.parquet'
  (FORMAT PARQUET, COMPRESSION zstd, ROW_GROUP_SIZE 100000);
"

# FEMA NFHL: EPSG:4269 (per the data; config says 4326) -> EPSG:4326
duckdb -c "
INSTALL spatial; LOAD spatial;
COPY (
  WITH t AS (
    SELECT
      * EXCLUDE (geometry),
      ST_MakeValid(ST_Transform(geometry, 'EPSG:4269', 'EPSG:4326', always_xy := true)) AS geometry
    FROM read_parquet('data/bronze/bronze_fema_nfhl.parquet')
  )
  SELECT
    *,
    struct_pack(
      xmin := ST_XMin(geometry),
      ymin := ST_YMin(geometry),
      xmax := ST_XMax(geometry),
      ymax := ST_YMax(geometry)
    ) AS bbox
  FROM t
  ORDER BY ST_Hilbert(
    geometry,
    {min_x: -95.96, min_y: 29.49, max_x: -94.91, max_y: 30.17}::BOX_2D
  )
) TO 'data/silver/silver_fema_nfhl.parquet'
  (FORMAT PARQUET, COMPRESSION zstd, ROW_GROUP_SIZE 100000);
"

# Census tracts: EPSG:4269 -> EPSG:4326
duckdb -c "
INSTALL spatial; LOAD spatial;
COPY (
  SELECT
    * EXCLUDE (geometry),
    ST_Transform(geometry, 'EPSG:4269', 'EPSG:4326', always_xy := true) AS geometry,
    struct_pack(
      xmin := ST_XMin(ST_Transform(geometry, 'EPSG:4269', 'EPSG:4326', always_xy := true)),
      ymin := ST_YMin(ST_Transform(geometry, 'EPSG:4269', 'EPSG:4326', always_xy := true)),
      xmax := ST_XMax(ST_Transform(geometry, 'EPSG:4269', 'EPSG:4326', always_xy := true)),
      ymax := ST_YMax(ST_Transform(geometry, 'EPSG:4269', 'EPSG:4326', always_xy := true))
    ) AS bbox
  FROM read_parquet('data/bronze/bronze_census_tracts.parquet')
  ORDER BY ST_Hilbert(
    ST_Transform(geometry, 'EPSG:4269', 'EPSG:4326', always_xy := true),
    {min_x: -95.96, min_y: 29.49, max_x: -94.91, max_y: 30.17}::BOX_2D
  )
) TO 'data/silver/silver_census_tracts.parquet'
  (FORMAT PARQUET, COMPRESSION zstd, ROW_GROUP_SIZE 100000);
"

# TIGER counties: EPSG:4269 -> EPSG:4326
duckdb -c "
INSTALL spatial; LOAD spatial;
COPY (
  SELECT
    * EXCLUDE (geometry),
    ST_Transform(geometry, 'EPSG:4269', 'EPSG:4326', always_xy := true) AS geometry,
    struct_pack(
      xmin := ST_XMin(ST_Transform(geometry, 'EPSG:4269', 'EPSG:4326', always_xy := true)),
      ymin := ST_YMin(ST_Transform(geometry, 'EPSG:4269', 'EPSG:4326', always_xy := true)),
      xmax := ST_XMax(ST_Transform(geometry, 'EPSG:4269', 'EPSG:4326', always_xy := true)),
      ymax := ST_YMax(ST_Transform(geometry, 'EPSG:4269', 'EPSG:4326', always_xy := true))
    ) AS bbox
  FROM read_parquet('data/bronze/bronze_tiger_counties.parquet')
  ORDER BY ST_Hilbert(
    ST_Transform(geometry, 'EPSG:4269', 'EPSG:4326', always_xy := true),
    {min_x: -95.96, min_y: 29.49, max_x: -94.91, max_y: 30.17}::BOX_2D
  )
) TO 'data/silver/silver_tiger_counties.parquet'
  (FORMAT PARQUET, COMPRESSION zstd, ROW_GROUP_SIZE 100000);
"
