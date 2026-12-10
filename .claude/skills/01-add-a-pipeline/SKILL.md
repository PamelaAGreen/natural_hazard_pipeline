---
name: 01-add-a-pipeline
description: Create a new ingest pipeline by writing a YAML config. Use when the user says "add a source," "new pipeline," "ingest [dataset]," or names a dataset that has no config in configs/ yet. The config is the whole pipeline definition; no code gets written by this skill.
---

Source: Matt Forrest, SpatialLab pipelines roadmap (https://forrest.nyc/go/spatial-lab/).

# Add a Pipeline

A pipeline here is a YAML file. This skill writes that file and nothing else.

## Steps

1. Ask the user for anything you don't have. You need: the source URL, what spatial or attribute filter applies (if any), and the native CRS if they know it. Do not guess any of these.

2. Copy `configs/_template.yaml` as your starting point. Name the new file `NN_source_name.yaml` using the next free number in `configs/`.

3. Pick the tool using this order, and stop at the first match:
   - Source is Parquet on S3/HTTP, or a database → `duckdb`
   - Source is a shapefile, geodatabase, or any vector file format, zipped or not → `ogr2ogr`
   - Source is raster, NetCDF, or needs a STAC search → `python`, and name the script
   Simplest tool that works wins. Never reach for a bigger tool than the source needs.

4. Fill in every field. Rules that always apply:
   - `bbox: aoi` if a bounding box filter is wanted — never inline coordinates
   - `output.dir` is `data/bronze`, `output.file` starts with `bronze_`
   - `crs.native` is what the source ships in; `notes` says anything a human would want to know in six months

5. Show the finished YAML to the user and ask them to confirm before saving. Point out anything you were unsure about.

## What this skill never does

- Write or modify scripts
- Run anything
- Invent a URL or filter the user didn't give you

To actually run the new pipeline, use `01-run-a-pipeline`.