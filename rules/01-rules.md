# Rules for AI agents in this repo (Week 1, no-fuss edition)

Save this file as `.clinerules` and as `AGENTS.md` at the repo root.

```
# Ingest rules. Short list. Follow all of them.

1. Every pipeline starts from a YAML file in configs/. No config, no code.
   Read the config before doing anything.

2. The bounding box comes from configs/_aoi.yaml. Never type coordinates
   by hand. Never define them a second time anywhere.

3. Never invent a URL, a directory, a file name, or a column. All of
   those come from the config or the contract. If it's not written down,
   ask me.

4. Land data raw. No cleaning, no reprojecting, no renaming during
   ingest. Record the native CRS in the log; change nothing.

5. Output is GeoParquet (zstd) for anything with geometry, plain
   Parquet for tables. Never CSV, GeoJSON, or Shapefile as output.

6. Print a row count at the end of every run. A run without a count
   didn't happen.

7. Before writing or running anything, tell me your plan in 3 bullets:
   what you'll create, what you'll run, what you won't touch.

8. Show me every command before you run it. Never run anything that
   deletes or overwrites data outside data/bronze/.

9. One pipeline per task. Finish it, show the row count, stop.

10. Fail loudly. No try/except that hides an error. If a download
    fails, I want to see it fail.
```