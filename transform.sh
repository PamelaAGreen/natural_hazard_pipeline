#!/bin/sh
# transform.sh — nightly step 4: run every transform/NN_*.sql in order,
# stopping at the first failure. Each file is CREATE OR REPLACE, so a
# rerun gives the same result. Transforms read lake tables by name.
#
# A transform is skipped when nothing it depends on has changed since it
# last ran: no new snapshot, no rewritten file. Its fingerprint is the
# hash of its SQL file plus the data-file list of every lake table the
# SQL reads (a rewritten table gets a new data file), recorded in
# data/catalog/transform_checksums.tsv. It is rebuilt if the fingerprint
# differs, was never recorded, or its output table is missing.
#
#   ./transform.sh           run, skipping transforms whose inputs are unchanged
#   ./transform.sh --force   rebuild every transform regardless
set -e
cd "$(dirname "$0")"

CATALOG="data/catalog/groundwork.ducklake"
LAKE_DATA="data/lake/"
CHECKSUMS="data/catalog/transform_checksums.tsv"   # file, sha256, snapshot, date

FORCE=0
case "${1:-}" in
  "")      ;;
  --force) FORCE=1 ;;
  *)       echo "Usage: $0 [--force]" >&2; exit 1 ;;
esac

# One scalar from the lake (a failing query aborts the run, loudly)
lake_value() {
  duckdb -noheader -list -c "LOAD ducklake; LOAD spatial;
ATTACH 'ducklake:${CATALOG}' AS lake (DATA_PATH '${LAKE_DATA}');
$1" | tail -1
}

# Fingerprint: the SQL text plus each input table's current data files
inputs_sum() {
  {
    cat "$1"
    for T in $2; do
      echo "table $T"
      lake_value "SELECT coalesce(string_agg(data_file || '|' || data_file_size_bytes || '|' || coalesce(delete_file, ''), ';' ORDER BY data_file), 'NO FILES') FROM ducklake_list_files('lake', '$T');"
    done
  } | shasum -a 256 | awk '{ print $1 }'
}

for f in transform/[0-9]*.sql; do
  echo "--- $f ---"

  # Output table = the one this file creates; inputs = every other
  # lake.<name> the SQL (comments stripped) mentions
  OUT=$(grep -v '^[[:space:]]*--' "$f" | grep -oiE 'CREATE OR REPLACE TABLE lake\.[a-z0-9_]+' | head -1 | sed -E 's/.*lake\.//')
  [ -n "$OUT" ] || { echo "$f: no CREATE OR REPLACE TABLE lake.<name> found" >&2; exit 1; }
  IN=$(grep -v '^[[:space:]]*--' "$f" | grep -oE 'lake\.[a-z0-9_]+' | sed 's/^lake\.//' | sort -u | grep -vx "$OUT" || true)

  SUM=$(inputs_sum "$f" "$IN")

  if [ "$FORCE" = 0 ]; then
    LAST=""
    [ ! -f "$CHECKSUMS" ] || LAST=$(awk -F'\t' -v t="$f" '$1 == t { print $2 }' "$CHECKSUMS")
    EXISTS=$(lake_value "SELECT count(*) FROM duckdb_tables() WHERE database_name = 'lake' AND table_name = '$OUT';")
    if [ "$SUM" = "$LAST" ] && [ "$EXISTS" -gt 0 ]; then
      SNAP=$(awk -F'\t' -v t="$f" '$1 == t { print $3 }' "$CHECKSUMS")
      ROWS=$(lake_value "SELECT count(*) FROM lake.$OUT;")
      echo "lake.${OUT}: inputs unchanged since snapshot ${SNAP}, skipped (rows=${ROWS})"
      continue
    fi
  fi

  # The file's SQL goes inside -c: .read is a shell command, not SQL, and
  # does not parse inside a -c string.
  duckdb -c "LOAD ducklake; LOAD spatial;
             ATTACH 'ducklake:${CATALOG}' AS lake (DATA_PATH '${LAKE_DATA}');
             $(cat "$f")"

  SNAP=$(lake_value "SELECT max(snapshot_id) FROM lake.snapshots();")
  ROWS=$(lake_value "SELECT count(*) FROM lake.$OUT;")

  # Record what was used, replacing this file's previous line
  [ ! -f "$CHECKSUMS" ] || { awk -F'\t' -v t="$f" '$1 != t' "$CHECKSUMS" > "${CHECKSUMS}.tmp"; mv -f "${CHECKSUMS}.tmp" "$CHECKSUMS"; }
  printf '%s\t%s\t%s\t%s\n' "$f" "$SUM" "$SNAP" "$(date '+%Y-%m-%d %H:%M:%S')" >> "$CHECKSUMS"

  echo "lake.${OUT}: rebuilt (rows=${ROWS}, snapshot ${SNAP})"
done
