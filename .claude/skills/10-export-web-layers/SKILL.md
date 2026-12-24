---
name: 10-export-web-layers
description: Export the lake's gold tables as web layers - PMTiles for the map layers, JSON for the small tables - from configs/_web.yaml with the card's tippecanoe settings, then report the verify lines (rows, features at max zoom, size against target). Use when the user says "export the web layers," "rebuild the map tiles," "export [layer] for the web," or after a gold table changed and the map should show it. One layer, or all, per task.
---

Written for this repo to run for any area of interest (Rhode Island is the worked example).

# Export Web Layers

The lake stays the source of truth. This skill turns chosen lake tables
into the files the map loads, in `web/data/`. The layers, columns and
filters come from `configs/_web.yaml`; every tippecanoe number comes from
`cards/10-card-pmtiles.md` (the script holds them, the card documents
them). If the user wants different columns, filters, zooms or targets,
they change the config or the card, not this skill and not the output.

The export works for any area of interest: the area is whatever the lake
tables were built for (`configs/_aoi.yaml`). Rhode Island is the worked
example: `towns` is 39 rows, `unit_not_assigned` 5, `flood_zones` 7,187,
`structures` 360,549, `buildings` 397,288. (`huc12`, `huc12_occupancy` and
`gauges` are still in the config but the map no longer uses them.)

## Steps

1. Read `configs/_web.yaml` (the layer's entry: source table, filter,
   columns, output, card section) and `cards/10-card-pmtiles.md` (the
   section named by the entry, and its size target). Run
   `scripts/10_export_web.sh list` to see the layer names.
2. Restate in 3 bullets: which layer(s), the source lake table and filter,
   and the output file under `web/data/` (and whether it is PMTiles or
   JSON). Wait for approval.
3. Show the command, wait, run it with the mgis environment active.
4. Report the script's verify lines and stop (see the verify block).

## The command

```bash
scripts/10_export_web.sh <layer>     # one layer, by its name: in the config
scripts/10_export_web.sh all         # every layer, one after the other
```

Run it from the repo root. The script attaches the lake read-only, writes
FlatGeobuf or JSON to `data/_tmp/`, runs tippecanoe for PMTiles layers,
checks the result, and only then moves the file into `web/data/`. Do not
rebuild its steps by hand.

Changing a layer (columns, filter, zooms, flags, size target): edit
`configs/_web.yaml` or `cards/10-card-pmtiles.md` first, with the user's
approval, show the diff, then run the script. If the card's numbers change,
the card block inside `scripts/10_export_web.sh` must match; say so and ask
before editing the script. Never edit, patch or hand-copy a file in
`web/data/`.

## Verify block (the script runs all of it; report the lines as written)

```text
PASS|FAIL  rows exported = lake rows: N = N
PASS|FAIL  features at zoom {max} = lake rows: N = N        (PMTiles layers)
PASS|FAIL  size X MB (bytes) under the card's {target}      (PMTiles layers)
INFO       size X MB; the card sets no size target for JSON (JSON layer)
ALLOWED    missing at zoom {max}: {id column}=... area=... m2 ...   (flood_zones, buildings only)
```

`ALLOWED` lines are the one tolerance, for `flood_zones` and `buildings` only: a polygon
may be missing at the max zoom if its area is under 10 m² (measured in
`measure_crs`) and no structure in `lake.structures_master` falls inside
it; the card says why (a sliver thinner than a 0.45 m pixel cannot be
drawn). Report every `ALLOWED` line with its id (`FLD_AR_ID` for flood zones, `build_id` for buildings) and area, never
summarise them away. Any other missing polygon is a `FAIL`. Do not widen
the tolerance (area, structures or layers) to make a run pass; that is a
change to the card and the script, with approval.

Then confirm the file landed:

```bash
ls -lh web/data/{output_file}
```

Report, per layer: the lake row count, the feature count at the max zoom
(PMTiles) or the row count in the file (JSON), the size against the
target, and the final `rows=` line. For `all`, also report which layers
failed, if any.

If any line says FAIL, say so plainly: name the layer and the check, show
the numbers, and say that the old file in `web/data/` was not replaced.
Do not explain it away, and do not loosen a check, a target or a flag to
make it pass. Something is off and the user should look; changes go through
the config or the card, with approval.

## This skill never

- Writes to the lake (the script attaches it read-only), reads from
  `data/bronze/` or any raw file, or derives new columns or rules in the
  config: flood bands, occupancy groups and totals stay in `transform/`.
  The config only selects and rounds columns.
- Puts a file in `web/data/` that failed a check, or edits one by hand.
- Invents a layer, column, URL, path or coordinate: names come from the
  config, the area from `configs/_aoi.yaml`, or it asks.
- Changes the config, the card or the script without the user's approval.
- Runs in the nightly flow (`run_nightly.sh`, `nightly_flow.py`), or
  commits `web/data/` tiles without the user's word.
