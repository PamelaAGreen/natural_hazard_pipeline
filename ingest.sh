#!/bin/sh
set -e

python3 scripts/01_overture_buildings.py
./scripts/02_hcad_parcels.sh
./scripts/03_fema_nfhl.sh
./scripts/04_census_tracts.sh
./scripts/05_usfs_wildfire.sh
./scripts/06_tiger_counties.sh
