---
name: 02-write-optimal-cog
description: Convert a GeoTIFF or other raster into an optimal Cloud-Optimized GeoTIFF using the card's decisions - block size, overviews, compression, NODATA - then verify the layout with gdalinfo. Use when the user says "make this a COG," "optimize this raster," or "write optimal COG." One raster per task.
---

Source: Matt Forrest, SpatialLab pipelines roadmap (https://forrest.nyc/go/spatial-lab/).

# Write Optimal COG

Format work only: this skill applies a fixed gdal_translate recipe to a
raster the user already has. (Writing pipeline scripts that FETCH rasters
is week 9's skill, not this one.) Every choice comes from
`cards/02-card-cog.md`.

## Steps

1. Read the card. Then ask the user the card's decisions if they haven't
   said: overviews needed (will a human view this on a map)? NODATA
   value? Web-optimized? Lossless or is this display imagery?
   Do NOT guess any of these. The card explains each choice — quote it.
2. Restate in 3 bullets: input, the chosen options, output path.
   Wait for approval.
3. Build from the template, show the command, wait, run.
4. Run the verify block, report, stop.

## The command template

```bash
gdal_translate -of COG {input.tif} {output_dir}/{name}_cog.tif \
  -co COMPRESS=DEFLATE \
  -co BLOCKSIZE=512 \
  -co OVERVIEW_RESAMPLING=AVERAGE \
  -co NUM_THREADS=ALL_CPUS
```

Adjust ONLY per the user's card decisions:
- No overviews needed → add `-co OVERVIEWS=NONE`
- NODATA declared → add `-a_nodata {value}`
- Web-optimized for standard web maps → add `-co TILING_SCHEME=GoogleMapsCompatible`
- Display imagery, lossy OK → `COMPRESS=JPEG` (never for data you compute on)
- Float data needing controlled precision → `COMPRESS=LERC`

Output naming: source name + `_cog.tif`, in the same directory tier the
source came from (bronze rasters stay in `data/bronze/rasters/`).

## Verify block

```bash
gdalinfo {output} | grep -E "LAYOUT|Block=|Overviews|NoData|Compression"
```

Report four lines: layout says COG, block size matches the card (512),
overviews present or absent as decided, NODATA declared as decided.
Then file sizes before/after with `ls -lh`. If any line disagrees with
the decisions from step 1, the conversion failed — say so.

## This skill never

- Picks NODATA, compression, or tiling scheme silently
- Reprojects (that's a decision the user makes explicitly, and rarely here)
- Writes a Python script — this is one command, and staying one command is the point
