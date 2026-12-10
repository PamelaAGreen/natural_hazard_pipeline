---
name: 09-write-a-raster-script
description: Write the Python script that a raster/STAC pipeline config points to. Use when a config has tool: python and its source.script doesn't exist yet, or the user says "write the script for config 07/08," "build the raster ingest," or "the landsat/nclimgrid script." Writes exactly one script driven entirely by its config. The most carefully fenced skill in this repo: every parameter comes from YAML, nothing is invented.
---

Source: Matt Forrest, SpatialLab pipelines roadmap (https://forrest.nyc/go/spatial-lab/).
Adapted by Pamela Green to run for any area of interest (Rhode Island is the worked example).

# Write a Raster Script

A raster pipeline is still just a config. The script you write here is a
disposable translator: config in, raster out. If the script contains a
single hardcoded value, it's wrong.

## Before writing anything

1. Read the config, and configs/_aoi.yaml if it references `aoi` or
   `aoi_padded`. Read the config's `notes` — they contain decisions
   already made for you.
2. Restate to the user, in plain lines: source, filter (bbox, dates,
   cloud, years — whatever the config has), output path and format,
   and the chunking if the notes specify one. Wait for approval.
3. If any parameter you need is not in the config or _aoi.yaml, stop
   and ask. Do not fill gaps with sensible-sounding values. There are
   no sensible-sounding values in someone else's pipeline.

## The script contract (all seven, every time)

1. Takes exactly one argument: `--config path/to/config.yaml`. Reads
   EVERYTHING from it. The same script must work unchanged if the
   config's bbox, dates, or paths change.
2. Resolves `bbox: aoi` / `aoi_padded` by reading configs/_aoi.yaml.
   No coordinate literals anywhere in the file. Ever.
3. Writes only to `output.dir`/`output.file` from the config. Creates
   the directory if missing. Touches nothing else on disk.
4. Prints a proof line at the end: pixel dimensions or array shape,
   plus min/max of the primary variable. A run without numbers didn't
   happen.
5. No try/except anywhere. If the download fails or the bbox misses
   the grid, the script dies loudly with the real error.
6. Fewer than ~80 lines. If it's growing past that, stop and tell the
   user the config is asking for too much — split the config.
7. Chunking (Zarr outputs): from the config notes. For this project
   that means all of time, small spatial windows. If notes are silent
   on chunks, ask; never pick chunk sizes yourself.

## Known shapes in this repo

- STAC + clip (config 07): pystac-client search with the config's
  collection, datetime, cloud filter and bbox → pick asset → rioxarray
  open → clip_box with the same bbox → write COG.
- NetCDF subset (config 08): download the config's URLs → xarray open
  → subset to padded bbox and last N years → write Zarr v3, zstd,
  consolidated metadata, chunks per notes.

Use these shapes. Do not introduce dask, parallelism, retries, caching,
or a class hierarchy. Boring is correct.

## After writing

1. Show the full script and wait for approval before saving.
2. Give the run command (`python3 scripts/x.py --config configs/NN_x.yaml`)
   and the sanity band the user should check against — from the config
   notes (e.g., a plausible summer tmax range in °C for the AOI's
   climate, written in the config before the run). If the
   output fails the sanity band, the run failed, whatever the exit code said.

## What this skill never does

- Write a script for a config that doesn't exist (use 01-add-a-pipeline first)
- Modify a config to fit the script — it's always the other way around
- Run the script without showing the command first
- Install packages silently: state what's needed (pystac-client,
  rioxarray, xarray, zarr) and let the user install