# Card: GeoParquet

The decisions, in order, with starting values. No hard rules exist; these are tested starting points. Adjust for your data and prove changes with numbers.

* **Sorting:** sort rows spatially, likely using a Hilbert curve (or another space-filling method). This is the highest-leverage decision on the card.
  * Pre-sorted sources (e.g. Overture) won't shrink much; the gain is query speed and even row groups. Tested on Overture buildings: same size, ~47x faster windowed query.
* **Ordering:** Parquet compresses away repetition between neighboring values, so ordered data cuts total file size, not just scan time.
* **Partitioning:** usually spatial is optimal across a whole dataset, but date or another field can be right too. Single metro: don't partition at all — sort and stop.
* **Compression:** ZSTD is good for most everything. Snappy is good for pure read-based analytics.
* **BBox column:** yes, include it.
* **Row groups:** start at 100,000 and adjust by data complexity (points vs. polygons).
* **CRS:** unify to one for the silver layer; default EPSG:4326 for ease. Transform for distance math later, in a compute step, never stored.
  * Silver CRS: `EPSG:4326`. Changing it means rebuilding every silver file and refreshing every lake table.
  * Measurement CRS: set as `measure_crs` in `configs/_aoi.yaml`, because it depends on the area.

## Verify, don't trust

An optimal file proves itself: fewer row groups touched on a bbox query, smaller on disk, bbox covering column present in the metadata. The skill's verify block checks all three.

## Go deeper

- https://sedona.apache.org/latest/api/sql/Optimizer/#push-spatial-predicates-to-geoparquet
- https://wherobots.com/blog/spatial-data-geoparquet-and-apache-sedona/
- https://dewey.dunnington.ca/post/2024/partitioning-strategies-for-bigger-than-memory-spatial-data
- https://dewey.dunnington.ca/post/2024/wrangling-and-joining-130m-points-with-duckdb--the-open-source-spatial-stack
- https://geomermaids.com/cookbook/geoparquet
