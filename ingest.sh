#!/bin/sh
# ingest.sh — nightly step 1: land bronze, one layer at a time, in config
# order. A layer whose new file is byte-identical to its bronze file is
# kept and logged as "unchanged".
#
# A layer that fails does NOT stop the night. Its bronze file is left as
# it was (01_ingest_bronze.sh never replaces bronze on failure), and the
# other layers carry on. Layers that failed are then retried, only those,
# RETRIES times, RETRY_WAIT seconds apart. If any layer still fails, the
# run ends with
#     INGEST PARTIAL: failed layers: <names>
# and exit status 3, so nothing mistakes it for green. Any other nonzero
# status would be a bug in this script.
#
# Run by hand, not nightly (large downloads that change yearly, or sources
# that no longer change; the WBD service often returns 504s):
#   scripts/01_ingest_bronze.sh usace_nsi_structures
#   scripts/01_ingest_bronze.sh mrlc_land_cover
#   scripts/01_ingest_bronze.sh usgs_wbd_huc12
# Configs 07 and 08 (Python rasters) are not run by 01_ingest_bronze.sh.
set -e
cd "$(dirname "$0")"

LAYERS="overture_buildings fema_nfhl census_tracts usfs_wildfire tiger_counties usgs_gauge_locations usgs_gauge_series_catalog usgs_gauge_daily nfip_claims nfip_policies"
RETRIES=2
RETRY_WAIT="${INGEST_RETRY_WAIT:-1500}"   # seconds; 1500 = 25 minutes (override only to test)

# Seconds one curl try may take in this nightly run (a hung request, as on
# Dec 16, would otherwise sit for 10 minutes). Hand runs leave it unset: no cap.
CURL_MAX_TIME=300
export CURL_MAX_TIME

FAILED=""
for L in $LAYERS; do
  scripts/01_ingest_bronze.sh "$L" || FAILED="$FAILED $L"
done

TRY=0
while [ -n "$FAILED" ] && [ "$TRY" -lt "$RETRIES" ]; do
  TRY=$((TRY + 1))
  echo "Layers failed:$FAILED. Retry $TRY of $RETRIES for those layers only, in $((RETRY_WAIT / 60)) minutes."
  sleep "$RETRY_WAIT"
  STILL=""
  for L in $FAILED; do
    scripts/01_ingest_bronze.sh "$L" || STILL="$STILL $L"
  done
  FAILED="$STILL"
done

if [ -n "$FAILED" ]; then
  echo "INGEST PARTIAL: failed layers:$FAILED"
  exit 3
fi
echo "INGEST OK: every layer landed"
