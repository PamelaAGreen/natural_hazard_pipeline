#!/bin/sh
# optimize.sh — nightly step 2: rebuild each silver layer whose
# bronze file is newer than its silver file (--if-changed), overwriting
# the old silver file (--force). Unchanged layers are skipped.
#
# Run by hand, not nightly (its bronze is only re-landed by hand):
#   scripts/02_optimize_silver.sh --force --if-changed usace_nsi_structures
#   scripts/02_optimize_silver.sh --force --if-changed usa_structures
#   scripts/02_optimize_silver.sh --force --if-changed census_cb_counties
#   scripts/02_optimize_silver.sh --force --if-changed census_cb_cousub
# usfs_wildfire and usgs_gauge_series_catalog are tables with no silver layer.
set -e
cd "$(dirname "$0")"

scripts/02_optimize_silver.sh --force --if-changed overture_buildings
scripts/02_optimize_silver.sh --force --if-changed fema_nfhl
scripts/02_optimize_silver.sh --force --if-changed census_tracts
scripts/02_optimize_silver.sh --force --if-changed tiger_counties
scripts/02_optimize_silver.sh --force --if-changed usgs_gauge_locations
scripts/02_optimize_silver.sh --force --if-changed usgs_gauge_daily
scripts/02_optimize_silver.sh --force --if-changed usgs_wbd_huc12
scripts/02_optimize_silver.sh --force --if-changed nfip_claims
scripts/02_optimize_silver.sh --force --if-changed nfip_policies
