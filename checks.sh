#!/bin/sh
# checks.sh — the contract gate. Reads every contracts/*.yaml, runs the
# fixed checks against data/silver/{table}.parquet, prints one table,
# exits nonzero on any violation. If a check needs to change, the
# CONTRACT changes, never this file.
#
# A contract with no top-level geometry: section (a table with no
# geometry column) skips validity, null_geom, extent and the quarantine
# copy; those rows are reported SKIP. Schema, volume and freshness
# still run for it.
set -eu
cd "$(dirname "$0")"

EXIT=0
TODAY=$(date +%Y%m%d)
NOW=$(date +%s)

# AOI: declared once in configs/_aoi.yaml (top-level keys only, not "padded")
aoi() { grep -E "^$1:" configs/_aoi.yaml | head -1 | sed -E 's/^[a-z]+:[[:space:]]*//; s/[[:space:]]*#.*$//'; }
WEST=$(aoi west); SOUTH=$(aoi south); EAST=$(aoi east); NORTH=$(aoi north)

# nested AOI box (e.g. metro): key inside a top-level section of _aoi.yaml
aoi_in() { awk -v s="$1:" -v k="$2:" '$0 ~ "^"s {f=1; next} f && /^[^ #]/ {f=0} f && $1==k {print $2}' configs/_aoi.yaml; }

# contract value: first "key: value" line, comment stripped
cval() { grep -E "^[[:space:]]*$2:" "$1" | head -1 | sed -E "s/^[[:space:]]*$2:[[:space:]]*//; s/[[:space:]]*#.*$//"; }

# one scalar from DuckDB (a failing query aborts the whole run, loudly)
q() { duckdb -noheader -list -c "LOAD spatial; $1" | tail -1; }

row() { printf '%-28s | %-12s | %-14s | %-14s | %s\n' "$1" "$2" "$3" "$4" "$5"; }
verdict() { if [ "$1" = "1" ]; then echo PASS; else echo FAIL; EXIT=1; fi; }

echo "=== contract gate $(date) ==="
row table check expected actual result
row ---------------------------- ------------ -------------- -------------- ------

for C in contracts/*.yaml; do
  T=$(cval "$C" table)
  TOL=$(cval "$C" tolerance_deg)
  MAXAGE=$(cval "$C" max_age_hours)
  MINROWS=$(cval "$C" min_rows)
  POLICY=$(cval "$C" on_violation)
  # No geometry: section = a table with no geometry column
  if grep -q '^geometry:' "$C"; then HASGEOM=1; else HASGEOM=0; fi
  if [ "$HASGEOM" = 1 ]; then
    BOX=$(cval "$C" bbox)
    if [ "$BOX" = aoi ]; then
      BW=$WEST; BS=$SOUTH; BE=$EAST; BN=$NORTH
    else
      BW=$(aoi_in "$BOX" west); BS=$(aoi_in "$BOX" south); BE=$(aoi_in "$BOX" east); BN=$(aoi_in "$BOX" north)
      [ -n "$BW$BS$BE$BN" ] || { echo "contract $C: extent.bbox '$BOX' not found in configs/_aoi.yaml" >&2; exit 1; }
    fi
  fi
  F="data/silver/$T.parquet"
  ROWFAIL=0

  [ -f "$F" ] || { row "$T" file exists missing FAIL; EXIT=1; continue; }

  # 1. SCHEMA: each required column present with the right type (prefix match: STRUCT matches STRUCT(...))
  for LINE in $(grep -E '^[[:space:]]*- \{name:' "$C" | sed -E 's/^[[:space:]]*- \{name: ([^,]+), type: ([^}]+)\}.*/\1:\2/'); do
    COL=${LINE%%:*}; TYP=${LINE#*:}
    OK=$(q "SELECT count(*) > 0 FROM (DESCRIBE SELECT * FROM read_parquet('$F')) WHERE column_name = '$COL' AND upper(column_type) LIKE upper('$TYP') || '%';")
    if [ "$OK" = "true" ]; then R=1; ACT=present; else R=0; ACT=missing/mistyped; fi
    row "$T" "schema:$COL" "$TYP" "$ACT" "$(verdict $R)"; [ "$R" = 1 ] || EXIT=1
  done

  if [ "$HASGEOM" = 1 ]; then
    # 2. VALIDITY
    N=$(q "SELECT count(*) FROM read_parquet('$F') WHERE NOT ST_IsValid(geometry);")
    [ "$N" = 0 ] && R=1 || { R=0; ROWFAIL=1; }
    row "$T" validity 0 "$N" "$(verdict $R)"; [ "$R" = 1 ] || EXIT=1

    # 3. NULL GEOMETRY
    N=$(q "SELECT count(*) FROM read_parquet('$F') WHERE geometry IS NULL;")
    [ "$N" = 0 ] && R=1 || { R=0; ROWFAIL=1; }
    row "$T" null_geom 0 "$N" "$(verdict $R)"; [ "$R" = 1 ] || EXIT=1

    # 4. EXTENT (also the de facto CRS check: wrong-CRS coordinates land nowhere near the AOI in degrees)
    EXT="ST_XMin(geometry) < $BW - $TOL OR ST_XMax(geometry) > $BE + $TOL OR ST_YMin(geometry) < $BS - $TOL OR ST_YMax(geometry) > $BN + $TOL"
    N=$(q "SELECT count(*) FROM read_parquet('$F') WHERE geometry IS NOT NULL AND ($EXT);")
    [ "$N" = 0 ] && R=1 || { R=0; ROWFAIL=1; }
    row "$T" extent 0 "$N" "$(verdict $R)"; [ "$R" = 1 ] || EXIT=1
  else
    # no geometry: section, so there is no geometry column to test
    row "$T" validity - "no geometry" SKIP
    row "$T" null_geom - "no geometry" SKIP
    row "$T" extent - "no geometry" SKIP
  fi

  # 5. VOLUME
  N=$(q "SELECT count(*) FROM read_parquet('$F');")
  [ "$N" -ge "$MINROWS" ] && R=1 || R=0
  row "$T" volume ">=$MINROWS" "$N" "$(verdict $R)"; [ "$R" = 1 ] || EXIT=1

  # 6. FRESHNESS: file age vs max_age_hours (macOS stat)
  AGE=$(( (NOW - $(stat -f %m "$F")) / 3600 ))
  [ "$AGE" -le "$MAXAGE" ] && R=1 || R=0
  row "$T" freshness "<=${MAXAGE}h" "${AGE}h" "$(verdict $R)"; [ "$R" = 1 ] || EXIT=1

  # Quarantine: copy offending rows, never remove anything
  if [ "$HASGEOM" = 1 ] && [ "$ROWFAIL" = 1 ] && [ "$POLICY" = quarantine ]; then
    mkdir -p data/quarantine
    OUT="data/quarantine/${T}_${TODAY}.parquet"
    duckdb -c "LOAD spatial; COPY (SELECT * FROM read_parquet('$F') WHERE NOT ST_IsValid(geometry) OR geometry IS NULL OR ($EXT)) TO '$OUT' (FORMAT PARQUET, COMPRESSION zstd);"
    echo "  quarantined offending rows: $OUT"
  fi
done

if [ "$EXIT" = 0 ]; then
  echo "=== gate: all contracts green ==="
else
  echo "=== gate: FAILED. The gate stopped the run; the lake was never touched. ==="
fi
exit $EXIT
