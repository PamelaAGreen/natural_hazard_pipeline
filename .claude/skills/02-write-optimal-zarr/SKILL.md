---
name: 02-write-optimal-zarr
description: Convert a NetCDF (or open dataset) into an optimal Zarr v3 store - chunks shaped to the access pattern, zstd, sharding, consolidated metadata - using a fixed snippet, then verify chunks and sanity. Use when the user says "convert to zarr," "optimize this NetCDF," or "write optimal zarr." One dataset per task.
---

Source: Matt Forrest, SpatialLab pipelines roadmap (https://forrest.nyc/go/spatial-lab/).
Adapted by Pamela Green to run for any area of interest (Rhode Island is the worked example).

# Write Optimal Zarr

Format work only: this skill fills in ONE fixed snippet for a file the
user already has. It does not fetch data and it does not write pipeline
scripts (that's week 9's skill). Every decision comes from
`cards/02-card-zarr.md`.

## Steps

1. Read the card. Ask the user the one decision that matters most,
   quoting the card: what's the access pattern?
   - Zonal stats / mapping → chunks: all of time, small spatial windows
   - Time series at points → chunks: few cells, long time runs
   Do not proceed without an answer, and never invent chunk sizes.
2. If the source should be subset (bbox, years), those values come from
   `configs/_aoi.yaml` and the dataset's config. Never typed by hand.
3. Restate in 3 bullets: input, chunk shape and why, output path.
   Wait for approval.
4. Fill the snippet below — substitutions only, no restructuring.
   Show it, wait, run it with python3.
5. Run the verify block, report, stop.

## The snippet (fixed — fill the CAPITALS, change nothing else)

```python
import xarray as xr

SRC = "INPUT_PATH"            # .nc file or existing store
OUT = "OUTPUT_PATH.zarr"      # data/<tier>/rasters/name.zarr

ds = xr.open_dataset(SRC)

# optional subset — values from _aoi.yaml / the config, or delete these lines
ds = ds.sel(lat=slice(SOUTH, NORTH), lon=slice(WEST, EAST))
ds = ds.sel(time=slice("START_DATE", None))

# chunks: from the card, per the user's access pattern (step 1)
ds = ds.chunk({"time": -1, "lat": 50, "lon": 50})

ds.to_zarr(OUT, zarr_format=3, mode="w", consolidated=True)
print("wrote", OUT)
for v in ds.data_vars:
    print(v, "shape", dict(ds[v].sizes), "chunks", ds[v].chunks and [c[0] for c in ds[v].chunks])
```

Notes for the fill-in:
- `time: -1` means "all of time in one chunk" — the zonal-stats pattern.
  For the time-series pattern the card flips it: small space, long time.
- Some datasets name coords `latitude/longitude` or `y/x`. Check with
  `ds.coords` first; never guess names.
- If a coordinate is descending (lat often is), the slice order flips.
  Check, don't assume.

## Verify block

```python
import xarray as xr, zarr
ds = xr.open_zarr("OUTPUT_PATH.zarr", consolidated=True)
v = list(ds.data_vars)[0]
print("chunks:", [c[0] for c in ds[v].chunks])
print("codec:", zarr.open("OUTPUT_PATH.zarr")[v].compressors)
print("min/max:", float(ds[v].min()), float(ds[v].max()))
```

Report: chunk shape matches the stated access pattern, zstd confirmed,
consolidated open worked (it did if this ran), and min/max passes
physical sanity (tmax in °C within the band the config notes give for
the AOI; if you see
-9999, NODATA leaked — the run failed regardless of exit code).

## This skill never

- Picks chunk shapes or sizes itself (the card + the user's access pattern decide)
- Grows the snippet into a script with functions, retries, or try/except
- Fetches remote data — the input is a file the user already has
