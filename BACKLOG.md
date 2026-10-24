# Backlog

- Lake growth: silver_usgs_gauge_daily writes a full copy nightly
  (~4-5 GB/year). Add DuckLake snapshot expiry, or switch this table
  to append.
  Partly done 2026-10-24: snapshots older than 30 days
  (configs/_lake.yaml) are now expired nightly, which caps this table at
  about 30 copies (~0.5 GB). Switching it to append would cut that
  further; still open.
