---
name: 08-benchmark-an-engine
description: Run the same spatial join in a second engine (SedonaDB, optionally PostGIS) and produce an honest comparison table - identical inputs, conditions printed, no winner declared without context. Use when the user says "benchmark it," "try SedonaDB," "compare engines," or "leaderboard time." The user reads the numbers; the skill only makes them comparable.
---

Source: Matt Forrest, SpatialLab pipelines roadmap (https://forrest.nyc/go/spatial-lab/).

# Benchmark an Engine

The point is not crowning an engine. It's proving the week's two
claims with your own hardware: the same SQL surface runs up and down
the ladder, and metro-scale joins are laptop work everywhere. Honest
benchmarks print their conditions; everything else is marketing.

## The honesty rules (before any code)

- Identical inputs: same two tables, exported once, read by every
  engine from the same files
- Semantically identical queries: same predicate, same join type —
  show all versions side by side and name the dialect differences
  (there should be only dialect differences)
- Conditions printed with every number: rows, machine, engine version
- Warm-up run discarded, timed run reported. One run each is fine —
  this is a teaching benchmark, not a paper.

## SedonaDB (the spatial-first engine, fixed snippet)

Install: `pip install "apache-sedona[db]"` (user runs it).

```python
# bench_sedonadb.py — same join, spatial-first engine
import sedona.db, time
sd = sedona.db.connect()
parcels = sd.read_parquet("data/export/parcels_for_bench.parquet")
zones   = sd.read_parquet("data/export/zones_for_bench.parquet")
parcels.to_view("p"); zones.to_view("z")
t = time.time()
n = sd.sql("""
  SELECT count(*) FROM p
  LEFT JOIN z ON ST_Within(ST_PointOnSurface(p.geometry), z.geometry)
""").collect()
print("sedonadb rows:", n, "seconds:", round(time.time()-t, 1))
```

(API surface per the installed version — check `sd.sql` works with a
SELECT 1 first; adjust from the error, not from imagination.)

## DuckDB (the incumbent, same files)

Same query via `duckdb -c`, `.timer on`, against the same exported
parquet files — NOT the lake tables, so both engines read identical
bytes.

## PostGIS (optional third, if week 8's container is up)

Load the two exports with ogr2ogr, add GIST indexes, run the same
query with `\timing`. Index build time gets reported separately from
query time — loading costs are real but they're a different number.

## The output table (always this shape)

| engine | version | rows | seconds | notes |

Plus one line of context: machine, and which file layout (the week 2
sorted GeoParquet — the layout is part of what's being measured).
NO "winner" line. The user writes the interpretation; differences
under 2x on a laptop are noise with a narrative.

## This skill never

- Runs engines against different inputs or subtly different predicates
- Declares a winner
- Hides a slow result — slow findings are findings