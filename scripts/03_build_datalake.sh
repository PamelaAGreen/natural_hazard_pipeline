#!/usr/bin/env bash
# 03_build_datalake.sh
# =====================
# Build and manage the DuckLake catalog over the silver vector layers.
# Script version of the 03-set-up-ducklake, 03-refresh-a-table and
# 03-time-travel skills, for running without the agent.
#
# Usage (run from the repo root, with duckdb on your PATH):
#
#   scripts/03_build_datalake.sh setup
#       Create the catalog and register every data/silver/silver_*.parquet
#       file as a table with the same name. Runs once; stops if the
#       catalog already exists.
#
#   scripts/03_build_datalake.sh refresh <table>
#       Reload one table from its silver file in a single commit, and
#       report rows before, rows after and the new snapshot. Skipped when
#       the silver file's checksum matches the one recorded at the last
#       refresh (data/catalog/refresh_checksums.tsv). Refused, with no
#       commit, when the silver file has less than half the table's rows.
#       Creates the table (one commit) if it isn't in the lake yet.
#
#   scripts/03_build_datalake.sh history
#       List every snapshot in the lake.
#
#   scripts/03_build_datalake.sh rollback <table> <snapshot>
#       Restore a table to its contents at an earlier snapshot. This adds
#       a new commit; nothing in the history is rewritten. Clears the
#       table's recorded checksum so the next refresh reloads it.
#
#   scripts/03_build_datalake.sh expire [--dry-run]
#       Expire snapshots older than snapshot_retention_days (from
#       configs/_lake.yaml), then delete the data files that no remaining
#       snapshot uses. The current snapshot and every file the current
#       tables use are never touched. Time travel and rollback only reach
#       back that many days afterwards. --dry-run reports, changes nothing.
#
# Examples:
#   scripts/03_build_datalake.sh setup
#   scripts/03_build_datalake.sh refresh silver_census_tracts
#   scripts/03_build_datalake.sh rollback silver_census_tracts 9
#   scripts/03_build_datalake.sh expire --dry-run
#
# Only one program can write to the catalog at a time. Close the DuckDB
# UI (lake_ui.sh) and any lake.sh session before running this script.
#
# Rasters (COG, Zarr) are not registered: catalogs manage tables, and
# rasters stay as files.
#
# Settings you can change without editing the script:
#   SILVER_DIR   Folder holding the silver files (default data/silver).
#                e.g. SILVER_DIR=cold_test for a test of refresh's checks.

set -euo pipefail

CATALOG="data/catalog/groundwork.ducklake"
LAKE_DATA="data/lake/"
SILVER_DIR="${SILVER_DIR:-data/silver}"
CHECKSUMS="data/catalog/refresh_checksums.tsv"   # table, sha256, snapshot, date
LAKE_CONFIG="configs/_lake.yaml"                 # snapshot_retention_days

usage() {
  # print the header's Usage section, up to the "Only one program" note
  awk '/^# Usage/ { p = 1 } p && /^# Only one program/ { exit } p { sub(/^# ?/, ""); print }' "$0" >&2
  exit 1
}

# Checksum recorded for a table at its last refresh, or nothing
recorded_sum() {
  [[ -f "$CHECKSUMS" ]] || return 0
  awk -F'\t' -v t="$1" '$1 == t { print $2 }' "$CHECKSUMS"
}

# Drop a table's line from the checksum record
forget_sum() {
  [[ -f "$CHECKSUMS" ]] || return 0
  awk -F'\t' -v t="$1" '$1 != t' "$CHECKSUMS" > "${CHECKSUMS}.tmp"
  mv -f "${CHECKSUMS}.tmp" "$CHECKSUMS"
}

# Run SQL with the lake attached
lake_sql() {
  duckdb -c "LOAD ducklake; LOAD spatial;
ATTACH 'ducklake:${CATALOG}' AS lake (DATA_PATH '${LAKE_DATA}');
$1"
}

# Same, but print a single value with no table formatting
lake_value() {
  duckdb -noheader -list -c "LOAD ducklake; LOAD spatial;
ATTACH 'ducklake:${CATALOG}' AS lake (DATA_PATH '${LAKE_DATA}');
$1"
}

# Table names must be plain names (letters, numbers, underscores)
check_name() {
  [[ "$1" =~ ^[a-z0-9_]+$ ]] || { echo "Not a valid table name: $1" >&2; exit 1; }
}

[[ $# -ge 1 ]] || usage
COMMAND="$1"

case "$COMMAND" in

  setup)
    if [[ -e "$CATALOG" ]]; then
      echo "Catalog already exists: $CATALOG" >&2
      echo "Use 'refresh <table>' to reload a table instead." >&2
      exit 1
    fi
    shopt -s nullglob
    FILES=("$SILVER_DIR"/silver_*.parquet)
    [[ ${#FILES[@]} -gt 0 ]] || { echo "No silver_*.parquet files in $SILVER_DIR" >&2; exit 1; }

    mkdir -p "$(dirname "$CATALOG")" "$LAKE_DATA"

    # One CREATE TABLE per silver file; table name = file name minus .parquet
    SQL=""
    for f in "${FILES[@]}"; do
      name=$(basename "$f" .parquet)
      check_name "$name"
      echo "Registering $name"
      SQL+="CREATE TABLE lake.${name} AS SELECT * FROM read_parquet('${f}');"$'\n'
    done
    lake_sql "$SQL"

    echo
    echo "== Row counts: silver file vs lake table (must match) =="
    for f in "${FILES[@]}"; do
      name=$(basename "$f" .parquet)
      file_rows=$(duckdb -noheader -list -c "SELECT count(*) FROM read_parquet('${f}');")
      lake_rows=$(lake_value "SELECT count(*) FROM lake.${name};")
      printf "%-32s file=%-10s lake=%s\n" "$name" "$file_rows" "$lake_rows"
    done
    echo
    lake_sql "SELECT snapshot_id, snapshot_time FROM lake.snapshots();"
    ;;

  refresh)
    [[ $# -eq 2 ]] || usage
    TABLE="$2"
    check_name "$TABLE"
    FILE="${SILVER_DIR}/${TABLE}.parquet"
    [[ -f "$FILE" ]]    || { echo "Silver file not found: $FILE" >&2; exit 1; }
    [[ -e "$CATALOG" ]] || { echo "Catalog not found: $CATALOG (run setup first)" >&2; exit 1; }

    # Unchanged since the last refresh: a new snapshot would only copy
    # the same data again
    SUM=$(shasum -a 256 "$FILE" | awk '{ print $1 }')
    if [[ "$SUM" == "$(recorded_sum "$TABLE")" ]]; then
      SNAP=$(awk -F'\t' -v t="$TABLE" '$1 == t { print $3 }' "$CHECKSUMS")
      echo "lake.${TABLE}: ${FILE} unchanged since snapshot ${SNAP}, skipped"
      exit 0
    fi

    EXISTS=$(lake_value "SELECT count(*) FROM duckdb_tables()
                         WHERE database_name = 'lake' AND table_name = '${TABLE}';")
    if [[ "$EXISTS" -eq 0 ]]; then
      # First load: nothing to compare against, so no half-rows guard
      echo "lake.${TABLE} does not exist yet; creating it"
      BEFORE=0
      lake_sql "CREATE TABLE lake.${TABLE} AS SELECT * FROM read_parquet('${FILE}');"
    else
      BEFORE=$(lake_value "SELECT count(*) FROM lake.${TABLE};")
      FILE_ROWS=$(duckdb -noheader -list -c "SELECT count(*) FROM read_parquet('${FILE}');")
      # Refuse a big drop before committing: usually a broken upstream
      # file, not a real change, and the lake stays as it was
      if [[ "$BEFORE" -gt 0 && $(( FILE_ROWS * 2 )) -lt "$BEFORE" ]]; then
        echo "ERROR: ${FILE} has ${FILE_ROWS} rows; lake.${TABLE} has ${BEFORE}." >&2
        echo "That's less than half, so the refresh was refused and nothing was committed." >&2
        echo "Check the silver file and data/bronze/ingest_bronze.log." >&2
        exit 1
      fi

      # One statement = one commit: the table is never empty or half-loaded
      lake_sql "CREATE OR REPLACE TABLE lake.${TABLE} AS SELECT * FROM read_parquet('${FILE}');"
    fi
    AFTER=$(lake_value "SELECT count(*) FROM lake.${TABLE};")
    SNAP=$(lake_value "SELECT max(snapshot_id) FROM lake.snapshots();")

    # Record what was loaded, replacing the table's previous line
    forget_sum "$TABLE"
    printf '%s\t%s\t%s\t%s\n' "$TABLE" "$SUM" "$SNAP" "$(date '+%Y-%m-%d %H:%M:%S')" >> "$CHECKSUMS"

    echo "Table:        lake.${TABLE}"
    echo "Rows before:  ${BEFORE}"
    echo "Rows after:   ${AFTER}"
    echo "New snapshot: ${SNAP}"
    ;;

  history)
    [[ -e "$CATALOG" ]] || { echo "Catalog not found: $CATALOG" >&2; exit 1; }
    lake_sql "SELECT snapshot_id, snapshot_time, changes FROM lake.snapshots() ORDER BY snapshot_id;"
    ;;

  rollback)
    [[ $# -eq 3 ]] || usage
    TABLE="$2"
    VERSION="$3"
    check_name "$TABLE"
    [[ "$VERSION" =~ ^[0-9]+$ ]] || { echo "Snapshot must be a number: $VERSION" >&2; exit 1; }
    [[ -e "$CATALOG" ]] || { echo "Catalog not found: $CATALOG" >&2; exit 1; }

    NOW=$(lake_value "SELECT count(*) FROM lake.${TABLE};")
    THEN=$(lake_value "SELECT count(*) FROM lake.${TABLE} AT (VERSION => ${VERSION});")
    echo "Rows now: ${NOW}    Rows at snapshot ${VERSION}: ${THEN}"

    # The rollback is a new commit holding the old contents
    lake_sql "CREATE OR REPLACE TABLE lake.${TABLE} AS
      SELECT * FROM lake.${TABLE} AT (VERSION => ${VERSION});"

    AFTER=$(lake_value "SELECT count(*) FROM lake.${TABLE};")
    SNAP=$(lake_value "SELECT max(snapshot_id) FROM lake.snapshots();")
    # The lake no longer matches the silver file, so the next refresh
    # must not be skipped
    forget_sum "$TABLE"
    echo "Restored lake.${TABLE} to snapshot ${VERSION}: ${AFTER} rows, new snapshot ${SNAP}."
    echo "Remember: the silver file in ${SILVER_DIR}/ is unchanged. Rebuild it if it's the broken one."
    ;;

  expire)
    DRY=false
    if [[ $# -eq 2 && "$2" == "--dry-run" ]]; then DRY=true
    elif [[ $# -ne 1 ]]; then usage
    fi
    [[ -e "$CATALOG" ]]     || { echo "Catalog not found: $CATALOG" >&2; exit 1; }
    [[ -f "$LAKE_CONFIG" ]] || { echo "Lake settings not found: $LAKE_CONFIG" >&2; exit 1; }
    DAYS=$(awk '$1 == "snapshot_retention_days:" { print $2; exit }' "$LAKE_CONFIG")
    [[ "$DAYS" =~ ^[0-9]+$ && "$DAYS" -gt 0 ]] \
      || { echo "snapshot_retention_days in $LAKE_CONFIG must be a whole number of days > 0 (got '$DAYS')" >&2; exit 1; }

    SIZE_BEFORE=$(du -sh "$LAKE_DATA" | awk '{ print $1 }')
    SNAPS_BEFORE=$(lake_value "SELECT count(*) FROM lake.snapshots();")
    echo "Expiring snapshots older than ${DAYS} days (${LAKE_CONFIG})$([[ $DRY == true ]] && echo ', dry run: nothing changes')"

    # Expire first: files only the expired snapshots used become scheduled
    # for deletion. Then delete everything scheduled (cleanup_all): its
    # older_than counts from scheduling, not from when a file was written.
    EXPIRED=$(lake_value "SELECT count(*) FROM ducklake_expire_snapshots('lake',
                            dry_run => ${DRY}, older_than => now() - INTERVAL '${DAYS} days');")
    CLEANED=$(lake_value "SELECT count(*) FROM ducklake_cleanup_old_files('lake',
                            dry_run => ${DRY}, cleanup_all => true);")

    SNAPS_AFTER=$(lake_value "SELECT count(*) FROM lake.snapshots();")
    echo "Snapshots expired: ${EXPIRED}  (${SNAPS_BEFORE} before, ${SNAPS_AFTER} after)"
    echo "Data files deleted: ${CLEANED}"
    echo "data/lake/: ${SIZE_BEFORE} before, $(du -sh "$LAKE_DATA" | awk '{ print $1 }') after"
    ;;

  *)
    usage
    ;;
esac
