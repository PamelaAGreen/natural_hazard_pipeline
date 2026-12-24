#!/bin/sh
# refresh_lake.sh — nightly step 3: reload each lake table from its
# silver file. A table whose silver file is unchanged since its last
# refresh is skipped (no new snapshot); one whose silver file has less
# than half its rows is refused and stops the run.
#
# Run by hand, not nightly (its silver is only rebuilt by hand):
#   scripts/03_build_datalake.sh refresh silver_usace_nsi_structures
#   scripts/03_build_datalake.sh refresh silver_usa_structures
#   scripts/03_build_datalake.sh refresh silver_census_cb_counties
#   scripts/03_build_datalake.sh refresh silver_census_cb_cousub
set -e
cd "$(dirname "$0")"

scripts/03_build_datalake.sh refresh silver_overture_buildings
scripts/03_build_datalake.sh refresh silver_fema_nfhl
scripts/03_build_datalake.sh refresh silver_census_tracts
scripts/03_build_datalake.sh refresh silver_tiger_counties
scripts/03_build_datalake.sh refresh silver_usgs_gauge_locations
scripts/03_build_datalake.sh refresh silver_usgs_gauge_daily
scripts/03_build_datalake.sh refresh silver_usgs_wbd_huc12
scripts/03_build_datalake.sh refresh silver_nfip_claims
scripts/03_build_datalake.sh refresh silver_nfip_policies

# Expire snapshots past configs/_lake.yaml's retention and delete their files
scripts/03_build_datalake.sh expire
