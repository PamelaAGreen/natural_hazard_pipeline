---
name: 01-run-a-pipeline
description: Turn a config in configs/ into a working command and run it. Use when the user says "run [pipeline]," "ingest [source]," "land the data," or "run all pipelines." Reads the YAML, builds the command from the templates below, shows it, waits for approval, runs it, reports the row count.
---

Source: Matt Forrest, SpatialLab pipelines roadmap (https://forrest.nyc/go/spatial-lab/).
Adapted by Pamela Green to run for any area of interest (Rhode Island is the worked example).

# Run a Pipeline

Every config maps to one command. Build it from the matching template, show it, get approval, run it, print the count.

## Steps

1. Read the named config in `configs/`, and read `configs/_aoi.yaml` if the config says `bbox: aoi`.
2. Build the command from the template matching the config's `tool` (below). Substitute values ONLY from the config and the AOI file.
3. Show the full command and wait for approval.
4. Run it. Then print the row count using the count command at the bottom.
5. Report: pipeline name, output path, row count, native CRS from the config. Stop.

Config values may contain `{state_fips}` (`44`), `{county_fips}` (`'44001','44003',...`) or `{county_fips3}` (`'001','003',...`). Fill them from `state_fips` and `county_fips` in `configs/_aoi.yaml` before building the command, and show the expanded command.

## Command templates

### tool: duckdb (Parquet over S3/HTTP, bbox filter)

```bash
duckdb -c "
INSTALL spatial; LOAD spatial; INSTALL httpfs; LOAD httpfs;
SET s3_region='us-west-2';
COPY (
  SELECT *
  FROM read_parquet('{source.url}', hive_partitioning=1)
  WHERE bbox.xmin > {aoi.west} AND bbox.xmax < {aoi.east}
    AND bbox.ymin > {aoi.south} AND bbox.ymax < {aoi.north}
) TO '{output.dir}/{output.file}'
  (FORMAT PARQUET, COMPRESSION zstd);
"
```

Drop the WHERE clause if the config has no bbox. The bbox struct columns exist in Overture data; for other Parquet sources ask the user what the geometry/bbox columns are called — do not guess.

### tool: duckdb (local PostGIS, incremental)

```bash
duckdb -c "
INSTALL postgres; LOAD postgres;
ATTACH 'dbname={source.dbname} host={source.host}' AS pg (TYPE postgres, READ_ONLY);
COPY (
  SELECT * FROM pg.{source.table}
  WHERE {source.cursor_column} > COALESCE(
    (SELECT max({source.cursor_column}) FROM read_parquet('{output.dir}/{output.file}')), '1900-01-01')
) TO '{output.dir}/{output.file}_increment.parquet' (FORMAT PARQUET, COMPRESSION zstd);
"
```

First run: if the output file doesn't exist yet, drop the WHERE clause and write the full table straight to `{output.file}`.

### tool: ogr2ogr (any vector file, zipped or remote)

```bash
ogr2ogr -f Parquet {output.dir}/{output.file} \
  /vsizip//vsicurl/{source.url} {source.layer} \
  -lco COMPRESSION=ZSTD
```

- Add `-where "{filter.where}"` if the config has an attribute filter.
- Local file instead of URL: drop `/vsicurl/`. Not zipped: drop `/vsizip/`.
- Never add `-t_srs`. We land raw (rule 4).

### tool: python (raster / NetCDF / STAC)

Run the script the config names, passing the config path:

```bash
python3 {source.script} --config configs/{this_config}.yaml
```

If the script doesn't exist yet, that's a separate task — tell the user, don't improvise one inside this run.

## Row count command

```bash
duckdb -c "SELECT count(*) AS rows FROM read_parquet('{output.dir}/{output.file}');"
```

## "Run all pipelines"

Run configs in numeric order, one at a time, count after each, and stop immediately on the first failure. Never continue past a failure.