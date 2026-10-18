# Card: Cloud-Optimized GeoTIFF (COG)

The decisions, in order. COG has more open questions than GeoParquet — that's honest, not a problem.

* **Single or split:** one giant COG or split by tile/area. Start single; split when a file gets unwieldy for your access pattern.
* **Internal block size:** 256×256 or 512×512. Start 512.
* **Overviews:** do you need them for visualization? If humans will look at this in a map, yes. Pure compute inputs can skip them.
* **Compression:** yes or no, then which: DEFLATE or LZW (lossless, safe default: DEFLATE), JPEG (lossy, imagery for display), LERC (controlled-precision floats).
* **NODATA and projection:** pick them deliberately and declare them. An undeclared NODATA poisons every mean downstream.
* **Web-optimized:** does this need to render on a standard web map? If yes, use the web-optimized tiling scheme.

## What nobody knows yet (straight from the CNG Guide)

* The size at which splitting across files beats a single file
* When to recommend particular internal tile sizes
* Compression impacts on HTTP transfer rates
* COG creation support varies across common tools

Translation: test on your data, and distrust anyone with confident universal answers here.
Source: https://guide.cloudnativegeo.org/cloud-optimized-geotiffs/cogs-details.html#what-we-dont-know-areas-of-research

## Verify, don't trust

gdalinfo must show: COG layout, your block size, overview levels if requested, declared NODATA. The skill's verify block checks it.
