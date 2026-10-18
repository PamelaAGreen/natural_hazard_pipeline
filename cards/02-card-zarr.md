# Card: Zarr

Zarr in simple terms: a stack of arrays. Each array represents a date or range of data; the stack is the Zarr. Most common home for weather and climate data. Best current source: the Cloud Native Geospatial Guide.

* **Chunking: the decision that matters most.** Size for ~1MB+ uncompressed per chunk, and shape chunks to the access pattern:
  - Zonal stats (our week 9 use): spatial windows across ALL of time → `time: all, y: small, x: small`
  - Time series at a point: a few cells across many time periods
  - Misaligned chunks mean every query fetches everything.
* **Sharding (v3):** use it. Packs many chunks into one object so big stores don't become millions of tiny files.
* **Compression:** default ZSTD is solid. Blosc with lz4 + shuffle can be dramatically smaller on smooth numeric data, but you need to test.
* **Consolidated metadata:** generally a good idea — one request reads the whole tree instead of one per array, which is the difference on object storage.
* **Version:** generally use v3.

## Verify, don't trust

Open the store, print chunk shapes and the compression codec, confirm consolidated metadata exists, and check min/max of the main variable against physical sanity. The skill's verify block does all four.

## Go deeper

- https://www.earthmover.io/blog/what-is-zarr
- https://github.com/earth-mover/workshop-cng-2025-zarr
- https://guide.cloudnativegeo.org/zarr/
