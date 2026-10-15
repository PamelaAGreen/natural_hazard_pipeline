#!/usr/bin/env bash
# Writes optimized silver GeoParquet for Overture buildings from bronze.
# Source: configs/01_overture_buildings.yaml (native CRS EPSG:4326, no transform)
# Numbers (compression, row groups) come from cards/02-card-geoparquet.md
set -euo pipefail

duckdb -c "
INSTALL spatial; LOAD spatial;
COPY (
  SELECT
    * EXCLUDE (geometry),
    geometry AS geometry,
    struct_pack(
      xmin := ST_XMin(geometry),
      ymin := ST_YMin(geometry),
      xmax := ST_XMax(geometry),
      ymax := ST_YMax(geometry)
    ) AS bbox
  FROM read_parquet('data/bronze/bronze_overture_buildings.parquet')
  ORDER BY ST_Hilbert(
    geometry,
    {min_x: -95.96, min_y: 29.49, max_x: -94.91, max_y: 30.17}::BOX_2D
  )
) TO 'data/silver/silver_overture_buildings.parquet'
  (FORMAT PARQUET, COMPRESSION zstd, ROW_GROUP_SIZE 100000);
"
