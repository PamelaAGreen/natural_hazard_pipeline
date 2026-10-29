#!/bin/sh
# ingest.sh — nightly step 1: land bronze, one layer per line, in config
# order. Each call stops the run on failure; a layer whose new file is
# byte-identical to its bronze file is kept and logged as "unchanged".
#
# Run by hand, not nightly (large downloads that change yearly, or sources
# that no longer change; the WBD service often returns 504s):
#   scripts/01_ingest_bronze.sh usace_nsi_structures
#   scripts/01_ingest_bronze.sh mrlc_land_cover
#   scripts/01_ingest_bronze.sh usgs_wbd_huc12
# Configs 07 and 08 (Python rasters) are not run by 01_ingest_bronze.sh.
set -e
cd "$(dirname "$0")"

scripts/01_ingest_bronze.sh overture_buildings
scripts/01_ingest_bronze.sh fema_nfhl
scripts/01_ingest_bronze.sh census_tracts
scripts/01_ingest_bronze.sh usfs_wildfire
scripts/01_ingest_bronze.sh tiger_counties
scripts/01_ingest_bronze.sh usgs_gauge_locations
scripts/01_ingest_bronze.sh usgs_gauge_series_catalog
scripts/01_ingest_bronze.sh usgs_gauge_daily
