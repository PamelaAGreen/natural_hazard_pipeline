#!/usr/bin/env bash
# 07_double_run.sh — the double-run proof: run ./run_nightly.sh twice, capture
# the state after each run, diff the two captures. Prints IDEMPOTENT, or the
# differences (and exits 1).
#
# After each run it captures, read-only (the lake is attached READ_ONLY):
#   - per table (every lake table, every silver file): row count, a hash of
#     whole rows, and a hash per column. sum(hash(...)) ignores row order, so
#     it compares content, not file bytes.
#   - the lake snapshot count
#   - gauge daily rows, NULL keys and duplicate keys (time_series_id, time)
#     in bronze, silver and the lake
#
# The 61-second pause gives each run its own log: run_nightly.sh names its log
# by minute (logs/run_YYYYMMDD_HHMM.log).
# Captures go to data/_tmp/ (not the repo).
#
# Run from the repo root, with duckdb on your PATH (mgis active):
#   scripts/07_double_run.sh
set -euo pipefail
cd "$(dirname "$0")/.."

CATALOG="data/catalog/groundwork.ducklake"
LAKE_DATA="data/lake/"
BRONZE_GAUGE="data/bronze/bronze_usgs_gauge_daily.parquet"
SILVER_GAUGE="data/silver/silver_usgs_gauge_daily.parquet"
LAKE_GAUGE="lake.silver_usgs_gauge_daily"
OUT_DIR="data/_tmp"
TAB=$(printf '\t')

mkdir -p "$OUT_DIR"

# Run SQL with the lake attached read-only; tab-separated rows, no header
q() {
  duckdb -noheader -list -separator "$TAB" -c "LOAD ducklake; LOAD spatial;
ATTACH 'ducklake:${CATALOG}' AS lake (DATA_PATH '${LAKE_DATA}', READ_ONLY);
$1"
}

# label, source (a table or a read_parquet(...) expression):
# row count, whole-row hash, one hash per column
table_stats() {
  local label="$1" src="$2" sql col
  sql="SELECT '${label}.rows' AS item, count(*)::VARCHAR AS v FROM ${src}
       UNION ALL SELECT '${label}.row_hash', sum(hash(t)::HUGEINT)::VARCHAR FROM ${src} t"
  while IFS= read -r col; do
    sql="${sql} UNION ALL SELECT '${label}.col.${col}', sum(hash(\"${col}\")::HUGEINT)::VARCHAR FROM ${src}"
  done < <(q "SELECT column_name FROM (DESCRIBE SELECT * FROM ${src});")
  q "${sql};"
}

# label, source: rows, NULL keys, duplicated keys, on (time_series_id, time)
gauge_keys() {
  local label="$1" src="$2"
  q "SELECT '${label}.rows', count(*)::VARCHAR FROM ${src}
     UNION ALL SELECT '${label}.null_keys', count(*)::VARCHAR FROM ${src}
       WHERE time_series_id IS NULL OR time IS NULL
     UNION ALL SELECT '${label}.duplicate_keys', count(*)::VARCHAR FROM
       (SELECT 1 FROM ${src} WHERE time_series_id IS NOT NULL AND time IS NOT NULL
        GROUP BY time_series_id, time HAVING count(*) > 1);"
}

# One capture file, state only (no timestamps)
capture() {
  local out="$1" t f
  {
    q "SELECT 'lake.snapshots', count(*)::VARCHAR FROM lake.snapshots();"
    for t in $(q "SELECT table_name FROM duckdb_tables() WHERE database_name = 'lake' ORDER BY table_name;"); do
      table_stats "lake.${t}" "lake.${t}"
    done
    for f in data/silver/*.parquet; do
      table_stats "silver_file.$(basename "$f" .parquet)" "read_parquet('${f}')"
    done
    gauge_keys "gauge_daily.bronze" "read_parquet('${BRONZE_GAUGE}')"
    gauge_keys "gauge_daily.silver" "read_parquet('${SILVER_GAUGE}')"
    gauge_keys "gauge_daily.lake"   "${LAKE_GAUGE}"
  } | sort > "$out"
  echo "capture: $(wc -l < "$out" | tr -d ' ') lines -> $out"
}

# Source the functions without running the proof (used to test capture alone)
[[ "${1:-}" == "--capture-only" ]] && { capture "${2:?usage: --capture-only <file>}"; exit 0; }

echo "=== run 1 ==="
./run_nightly.sh
capture "${OUT_DIR}/double_run_1.txt"

echo "Pausing 61 seconds so run 2 gets its own log..."
sleep 61

echo "=== run 2 ==="
./run_nightly.sh
capture "${OUT_DIR}/double_run_2.txt"

echo "=== diff run 1 / run 2 ==="
if diff -u "${OUT_DIR}/double_run_1.txt" "${OUT_DIR}/double_run_2.txt"; then
  echo "IDEMPOTENT"
else
  echo "DIFFERENCES FOUND (above)" >&2
  exit 1
fi
