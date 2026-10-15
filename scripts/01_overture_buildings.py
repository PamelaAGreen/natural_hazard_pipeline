import duckdb

duckdb.sql("""
    INSTALL spatial; LOAD spatial; INSTALL httpfs; LOAD httpfs;
    SET s3_region='us-west-2';
    COPY (
      SELECT *
      FROM read_parquet('s3://overturemaps-us-west-2/release/2026-08-19.0/theme=buildings/type=building/*', hive_partitioning=1)
      WHERE bbox.xmin > -95.96 AND bbox.xmax < -94.91
        AND bbox.ymin > 29.49 AND bbox.ymax < 30.17
    ) TO 'data/bronze/bronze_overture_buildings.parquet'
      (FORMAT PARQUET, COMPRESSION zstd);
""")

count = duckdb.sql(
    "SELECT count(*) AS rows FROM read_parquet('data/bronze/bronze_overture_buildings.parquet')"
).fetchone()[0]
print(f"rows: {count}")
