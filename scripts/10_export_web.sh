#!/usr/bin/env bash
# 10_export_web.sh
# =================
# Export one web layer (or all of them) from the lake, then prove the output.
# Reads configs/_web.yaml; the tippecanoe settings are on
# cards/10-card-pmtiles.md and held below.
#
# What it does, for one layer:
#   1. Reads the layer's entry from configs/_web.yaml (source table, filter,
#      columns with rounding, output, layer name, card section)
#   2. Builds the SELECT from that entry and exports it from the lake,
#      attached read-only, with DuckDB: FlatGeobuf (EPSG:4326, as stored)
#      for a PMTiles layer, JSON for a table. Intermediate files go in
#      data/_tmp/, never in web/
#   3. PMTiles layers: runs tippecanoe with the card section's settings
#   4. Writes to a temp file in data/_tmp/ first and moves it into web/data/
#      only when every check below passes; otherwise it exits with an error
#      and leaves any existing output untouched
#   5. Checks, and says plainly PASS or FAIL for each:
#        - rows exported = rows the lake gives for the same SELECT
#        - PMTiles: distinct features at the max zoom = lake rows
#          (a polygon cut by a tile edge shows up in several tiles, so
#          features are counted by id, not by tile row).
#          One narrow tolerance, FEMA flood zones and buildings only (on
#          the card): a missing polygon is ALLOWED when its area is under 10 m2
#          (measured in measure_crs) and no structure in
#          lake.structures_master falls inside it. Each allowed miss is
#          printed as an ALLOWED line with its id column and area. Any
#          other missing polygon is a FAIL.
#        - JSON: rows in the file = lake rows
#        - PMTiles: file size under the card's target
#
# Integer columns: tippecanoe reads integer columns from FlatGeobuf as
# strings ("42", not 42). For PMTiles layers every integer and decimal
# column is cast to DOUBLE, so tiles carry numbers; a column with round: 0
# is round(x)::DOUBLE, a whole number, and one with round: 1 is
# round(x, 1)::DOUBLE, one decimal place (shares, percentages), in tiles and
# in JSON. The JSON export keeps integers, and round: 0 gives BIGINT there.
#
# Usage (run from the repo root, with mgis active so duckdb and tippecanoe
# are on your PATH):
#   scripts/10_export_web.sh list | <layer> | all
#
#   list     Print the layers in configs/_web.yaml and stop.
#   <layer>  Export one layer by its name: and verify it.
#   all      Export every layer, one after the other. A layer that fails
#            leaves its old output in place; the run goes on to the next
#            layer and exits nonzero at the end.
#
# Examples:
#   scripts/10_export_web.sh list
#   scripts/10_export_web.sh huc12
#   scripts/10_export_web.sh all
#
# Output: the path set as output: path: in the config (under web/data/).
#
# Source of truth: the config holds the layers, columns and paths; the card
# holds the numbers and its reasons. If either changes, update this script
# to match.

set -euo pipefail

# ---- Config and lake (the catalog paths are the same as transform.sh) ----
WEB_CFG="configs/_web.yaml"
CATALOG="data/catalog/groundwork.ducklake"
LAKE_DATA="data/lake/"
TMP_DIR="data/_tmp"
AOI_FILE="configs/_aoi.yaml"

# Read one value from the AOI file: the first word after "key:", so
# comments on the line are ignored
aoi_value() {
  awk -v key="$1" '$1 == key":" { print $2; exit }' "$AOI_FILE"
}

# ---- Card values (keep in sync with cards/10-card-pmtiles.md) ----
# card_settings <card section name> sets MIN_ZOOM, MAX_ZOOM, CARD_FLAGS and
# the size target (TARGET_BYTES; 1 MB = 1,048,576 bytes). Every layer also
# gets --force, --layer and --output; see the build step.
# A layer may also set the zoom-max tolerance for missing polygons:
# TOL_ID_COL (the source column that names a polygon), TOL_AREA_M2 (a missing
# polygon must be smaller), TOL_STRUCTURES (no structure in this table may
# fall inside it) and TOL_MAX_MISSING (more misses than this always fail,
# without matching them). Layers without TOL_ID_COL allow no missing feature.
card_settings() {
  TOL_ID_COL=""; TOL_AREA_M2=""; TOL_STRUCTURES=""; TOL_MAX_MISSING=""
  case "$1" in
    "HUC12 polygons")
      MIN_ZOOM=7; MAX_ZOOM=12; TARGET_BYTES=1048576; TARGET_LABEL="1 MB"
      CARD_FLAGS="--detect-shared-borders --simplify-only-low-zooms --no-tiny-polygon-reduction" ;;
    "FEMA flood-zone polygons")
      MIN_ZOOM=8; MAX_ZOOM=14; TARGET_BYTES=52428800; TARGET_LABEL="50 MB"
      CARD_FLAGS="--detect-shared-borders --simplify-only-low-zooms --no-tiny-polygon-reduction-at-maximum-zoom --drop-smallest-as-needed"
      TOL_ID_COL="FLD_AR_ID"; TOL_AREA_M2=10; TOL_STRUCTURES="lake.structures_master"; TOL_MAX_MISSING=100 ;;
    "Gauge points")
      MIN_ZOOM=7; MAX_ZOOM=14; TARGET_BYTES=1048576; TARGET_LABEL="1 MB"
      CARD_FLAGS="--base-zoom=7" ;;
    "Structure points")
      MIN_ZOOM=11; MAX_ZOOM=14; TARGET_BYTES=52428800; TARGET_LABEL="50 MB"
      CARD_FLAGS="--base-zoom=13 --drop-rate=2.5 --drop-densest-as-needed" ;;
    "Building outlines")
      MIN_ZOOM=13; MAX_ZOOM=14; TARGET_BYTES=52428800; TARGET_LABEL="50 MB"
      CARD_FLAGS=""
      TOL_ID_COL="build_id"; TOL_AREA_M2=10; TOL_STRUCTURES="lake.structures_master"; TOL_MAX_MISSING=100 ;;
    "AOI outline")
      MIN_ZOOM=6; MAX_ZOOM=14; TARGET_BYTES=1048576; TARGET_LABEL="1 MB"
      CARD_FLAGS="--no-line-simplification --no-tiny-polygon-reduction" ;;
    "Town polygons")
      MIN_ZOOM=7; MAX_ZOOM=12; TARGET_BYTES=1048576; TARGET_LABEL="1 MB"
      CARD_FLAGS="--detect-shared-borders --simplify-only-low-zooms --no-tiny-polygon-reduction" ;;
    *)
      echo "No tippecanoe settings for card section '$1'. Sections: HUC12 polygons, FEMA flood-zone polygons, Gauge points, Structure points, Building outlines, AOI outline, Town polygons." >&2
      exit 1 ;;
  esac
}

# ---- Arguments ----
usage() {
  echo "Usage: $0 list | <layer> | all   e.g. $0 huc12" >&2
  exit 1
}
[[ $# -eq 1 ]] || usage
ARG="$1"
[[ -f "$WEB_CFG" ]] || { echo "Config not found: $WEB_CFG (run from the repo root)" >&2; exit 1; }

# ---- Reading configs/_web.yaml ----
# parse_web <layer>: one tab-separated line per field of that layer's entry:
#   source, filter, layer, card, format, path, and col<TAB>name<TAB>round|-
# parse_web "": the layer names, one per line. Inline comments and
# surrounding double quotes are removed.
parse_web() {
  awk -v want="$1" '
    function trim(s) { gsub(/^[ \t]+|[ \t]+$/, "", s); return s }
    function clean(v) {
      sub(/[ \t]+#.*$/, "", v); v = trim(v)
      if (v ~ /^".*"$/) v = substr(v, 2, length(v) - 2)
      return v
    }
    /^layers:/      { inl = 1; next }
    /^[A-Za-z]/     { inl = 0 }
    !inl            { next }
    /^[ \t]*(#|$)/  { next }
    {
      match($0, /^ */); ind = RLENGTH
      line = trim($0)
      if (ind == 2 && line ~ /^- name:/) {
        cur = clean(substr(line, 8)); sec = ""
        if (want == "") print cur
        next
      }
      if (want == "" || cur != want) next
      if (ind == 4) {
        key = line; sub(/:.*/, "", key)
        val = clean(substr(line, length(key) + 2))
        sec = (key == "columns" || key == "output") ? key : ""
        if (sec == "") print key "\t" val
      } else if (ind == 6 && sec == "columns" && line ~ /^- /) {
        item = clean(substr(line, 3))
        if (item ~ /^\{/) {
          nm = item; sub(/^\{name: */, "", nm); sub(/,.*/, "", nm)
          rd = item; sub(/.*round: */, "", rd); sub(/ *\}.*/, "", rd)
          print "col\t" nm "\t" rd
        } else {
          print "col\t" item "\t-"
        }
      } else if (ind == 6 && sec == "output") {
        key = line; sub(/:.*/, "", key)
        print key "\t" clean(substr(line, length(key) + 2))
      }
    }
  ' "$WEB_CFG"
}

# list: show the layers and stop
if [[ "$ARG" == "list" ]]; then
  printf '%-18s %-8s %-40s %s\n' LAYER FORMAT SOURCE OUTPUT
  for n in $(parse_web ""); do
    src="" fmt="" path=""
    while IFS=$'\t' read -r k a b; do
      case "$k" in source) src="$a" ;; format) fmt="$a" ;; path) path="$a" ;; esac
    done < <(parse_web "$n")
    printf '%-18s %-8s %-40s %s\n' "$n" "$fmt" "$src" "$path"
  done
  exit 0
fi

# all: one process per layer (set -e does not apply inside an if or ||
# list), so a failing layer exits nonzero here and the loop goes on; a
# failed layer leaves its old output in place
if [[ "$ARG" == "all" ]]; then
  FAILED=""
  for n in $(parse_web ""); do
    echo
    echo "################ $n ################"
    "$0" "$n" || FAILED="${FAILED:+$FAILED }$n"
  done
  echo
  if [[ -n "$FAILED" ]]; then
    echo "FAILED layers: $FAILED (their old outputs were not replaced)" >&2
    exit 1
  fi
  echo "All layers exported and verified."
  exit 0
fi

# ---- One layer ----
LAYER="$ARG"
[[ "$LAYER" =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]] || { echo "Bad layer name: $LAYER" >&2; exit 1; }

command -v duckdb >/dev/null || { echo "duckdb not found on PATH (activate mgis)" >&2; exit 1; }

SOURCE="" FILTER="" TILE_LAYER="" CARD="" FORMAT="" OUT="" COLS=""
while IFS=$'\t' read -r k a b; do
  case "$k" in
    source) SOURCE="$a" ;;
    filter) FILTER="$a" ;;
    layer)  TILE_LAYER="$a" ;;
    card)   CARD="$a" ;;
    format) FORMAT="$a" ;;
    path)   OUT="$a" ;;
    col)    COLS="${COLS:+$COLS
}$a|$b" ;;
  esac
done < <(parse_web "$LAYER")
if [[ -z "$SOURCE" ]]; then
  echo "No layer named $LAYER in $WEB_CFG. Layers: $(parse_web "" | tr '\n' ' ')" >&2
  exit 1
fi
for v in "$FILTER" "$TILE_LAYER" "$CARD" "$FORMAT" "$OUT" "$COLS"; do
  [[ -n "$v" ]] || { echo "$WEB_CFG: layer $LAYER is missing source, filter, columns, output, layer or card" >&2; exit 1; }
done
[[ "$SOURCE" =~ ^lake\.[A-Za-z_][A-Za-z0-9_]*$ ]] || { echo "$LAYER: source must be lake.<table>, got $SOURCE" >&2; exit 1; }
[[ "$OUT" == web/data/* ]] || { echo "$LAYER: output path must be under web/data/, got $OUT" >&2; exit 1; }
case "$FORMAT" in
  pmtiles) EXT="pmtiles" ;;
  json)    EXT="json" ;;
  *) echo "$LAYER: output format must be pmtiles or json, got $FORMAT" >&2; exit 1 ;;
esac
if [[ "$FORMAT" == "pmtiles" ]]; then
  command -v tippecanoe >/dev/null || { echo "tippecanoe not found on PATH (activate mgis)" >&2; exit 1; }
  [[ "$TILE_LAYER" =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]] || { echo "$LAYER: bad tile layer name: $TILE_LAYER" >&2; exit 1; }
  card_settings "$CARD"
  if [[ -n "$TOL_ID_COL" ]]; then
    [[ -f "$AOI_FILE" ]] || { echo "AOI file not found: $AOI_FILE" >&2; exit 1; }
    SILVER_CRS=$(aoi_value silver_crs)
    MEASURE_CRS=$(aoi_value measure_crs)
    [[ -n "$SILVER_CRS" && -n "$MEASURE_CRS" ]] || { echo "Could not read silver_crs and measure_crs from $AOI_FILE" >&2; exit 1; }
  fi
fi

FGB="$TMP_DIR/web_${LAYER}.fgb"
TMP_OUT="$TMP_DIR/web_${LAYER}.${EXT}"
IDS="$TMP_DIR/web_${LAYER}.ids"
for f in "$FGB" "$TMP_OUT"; do
  if [[ -e "$f" ]]; then
    echo "Temp file already exists: $f, probably from a run that was killed." >&2
    echo "Look at it, then delete it and run again." >&2
    exit 1
  fi
done
mkdir -p "$TMP_DIR" "$(dirname "$OUT")"
# Remove this run's temp files whatever happens, success included
trap 'rm -f "$FGB" "$TMP_OUT" "$IDS"' EXIT

# ---- The lake, read-only ----
LAKE_PRELUDE="LOAD ducklake; LOAD spatial;
ATTACH 'ducklake:${CATALOG}' AS lake (DATA_PATH '${LAKE_DATA}', READ_ONLY);"
q()  { duckdb -noheader -list -c "$LAKE_PRELUDE $1" | tail -1; }   # one value
qa() { duckdb -noheader -list -c "$LAKE_PRELUDE $1"; }             # all rows

human() { awk -v b="$1" 'BEGIN { printf "%.2f MB", b / 1048576 }'; }

echo "Layer:  $LAYER  ($SOURCE -> $OUT)"
WHERE=""
[[ "$FILTER" == "none" ]] || WHERE="WHERE ($FILTER)"
echo "Filter: $FILTER"

# ---- 1 and 2. Build the SELECT from the entry, checking every name ----
TYPES=$(qa "SELECT column_name || ' ' || column_type FROM (DESCRIBE SELECT * FROM $SOURCE);")
[[ -n "$TYPES" ]] || { echo "Could not read the columns of $SOURCE" >&2; exit 1; }

SELECT_LIST=""
while IFS='|' read -r col rnd; do
  [[ "$col" =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]] || { echo "$LAYER: bad column name: $col" >&2; exit 1; }
  ctype=$(printf '%s\n' "$TYPES" | awk -v c="$col" '$1 == c { print $2; exit }')
  [[ -n "$ctype" ]] || { echo "$LAYER: column $col is not in $SOURCE" >&2; exit 1; }
  if [[ "$rnd" != "-" ]]; then
    [[ "$rnd" == "0" || "$rnd" == "1" ]] || { echo "$LAYER: $col: only round: 0 (whole numbers) or round: 1 (one decimal place) is supported, got $rnd" >&2; exit 1; }
    if [[ "$rnd" == "1" ]]; then expr="round(\"$col\", 1)::DOUBLE"
    elif [[ "$FORMAT" == "pmtiles" ]]; then expr="round(\"$col\")::DOUBLE"
    else expr="round(\"$col\")::BIGINT"; fi
  elif [[ "$FORMAT" == "pmtiles" ]]; then
    case "$ctype" in
      TINYINT|SMALLINT|INTEGER|BIGINT|HUGEINT|UTINYINT|USMALLINT|UINTEGER|UBIGINT|UHUGEINT|DECIMAL*) expr="\"$col\"::DOUBLE" ;;
      *) expr="\"$col\"" ;;
    esac
  else
    expr="\"$col\""
  fi
  SELECT_LIST="${SELECT_LIST:+$SELECT_LIST, }$expr AS \"$col\""
done <<< "$COLS"
if [[ "$FORMAT" == "pmtiles" ]]; then
  printf '%s\n' "$TYPES" | grep -q '^geometry ' || { echo "$LAYER: $SOURCE has no geometry column" >&2; exit 1; }
  SELECT_LIST="$SELECT_LIST, geometry"
  if [[ -n "$TOL_ID_COL" ]]; then
    printf '%s\n' "$TYPES" | grep -q "^$TOL_ID_COL " || { echo "$LAYER: $SOURCE has no $TOL_ID_COL column (needed to name a missing polygon)" >&2; exit 1; }
  fi
fi

LAKE_ROWS=$(q "SELECT count(*) FROM $SOURCE $WHERE;")
echo "Lake rows for this SELECT: $LAKE_ROWS"
[[ "$LAKE_ROWS" -gt 0 ]] || { echo "$LAYER: the SELECT gives no rows; $OUT was not replaced." >&2; exit 1; }

FAIL=""
echo
echo "== Export from the lake (read-only) =="
if [[ "$FORMAT" == "pmtiles" ]]; then
  echo "Writing $FGB ..."
  # geometry_always_xy: write longitude, latitude as stored, not the
  # authority axis order (latitude first) that GDAL would pick for 4326
  duckdb -c "$LAKE_PRELUDE
SET geometry_always_xy = true;
COPY (SELECT $SELECT_LIST FROM $SOURCE $WHERE)
  TO '$FGB' (FORMAT GDAL, DRIVER 'FlatGeobuf', SRS 'EPSG:4326');"
  EXPORT_ROWS=$(duckdb -noheader -list -c "LOAD spatial; SELECT count(*) FROM ST_Read('$FGB');" | tail -1)
else
  echo "Writing $TMP_OUT ..."
  duckdb -c "$LAKE_PRELUDE
COPY (SELECT $SELECT_LIST FROM $SOURCE $WHERE)
  TO '$TMP_OUT' (FORMAT JSON, ARRAY true);"
  EXPORT_ROWS=$(duckdb -noheader -list -c "SELECT count(*) FROM read_json('$TMP_OUT');" | tail -1)
fi

# ---- 3. PMTiles layers: tippecanoe with the card's settings ----
if [[ "$FORMAT" == "pmtiles" ]]; then
  echo
  echo "== tippecanoe ($CARD) =="
  echo "tippecanoe --force --no-progress-indicator --layer=$TILE_LAYER --output=$TMP_OUT --minimum-zoom=$MIN_ZOOM --maximum-zoom=$MAX_ZOOM $CARD_FLAGS $FGB"
  # CARD_FLAGS is several flags in one string, so it is left unquoted
  # shellcheck disable=SC2086
  tippecanoe --force --no-progress-indicator "--layer=$TILE_LAYER" "--output=$TMP_OUT" \
    "--minimum-zoom=$MIN_ZOOM" "--maximum-zoom=$MAX_ZOOM" $CARD_FLAGS "$FGB"
fi

# ---- 5. Checks ----
echo
echo "== Checks (all must pass before $OUT is replaced) =="
if [[ "$EXPORT_ROWS" == "$LAKE_ROWS" ]]; then
  echo "PASS  rows exported = lake rows: $EXPORT_ROWS = $LAKE_ROWS"
else
  echo "FAIL  rows exported $EXPORT_ROWS, lake rows $LAKE_ROWS"
  FAIL="rows"
fi

if [[ "$FORMAT" == "pmtiles" ]]; then
  # Features at the max zoom, counted by id. tippecanoe numbers features of
  # an indexed FlatGeobuf by sequence, and the id survives tile clipping.
  tippecanoe-decode -Z"$MAX_ZOOM" -z"$MAX_ZOOM" "$TMP_OUT" \
    | sed -n 's/^{ "type": "Feature", "id": \([0-9][0-9]*\),.*/\1/p' | sort -u > "$IDS"
  TILE_FEATURES=$(wc -l < "$IDS" | tr -d ' ')
  if [[ "$TILE_FEATURES" == "$LAKE_ROWS" ]]; then
    echo "PASS  features at zoom $MAX_ZOOM = lake rows: $TILE_FEATURES = $LAKE_ROWS"
  elif [[ -z "$TOL_ID_COL" || "$TILE_FEATURES" -gt "$LAKE_ROWS" ]]; then
    echo "FAIL  features at zoom $MAX_ZOOM: $TILE_FEATURES, lake rows: $LAKE_ROWS"
    FAIL="${FAIL:+$FAIL, }features"
  elif [[ $((LAKE_ROWS - TILE_FEATURES)) -gt "$TOL_MAX_MISSING" ]]; then
    echo "FAIL  features at zoom $MAX_ZOOM: $TILE_FEATURES, lake rows: $LAKE_ROWS ($((LAKE_ROWS - TILE_FEATURES)) missing, more than the $TOL_MAX_MISSING the tolerance will check)"
    FAIL="${FAIL:+$FAIL, }features"
  else
    # Some polygons are missing at the max zoom. Match each one back to its
    # lake row (tippecanoe's feature id is its position in the FlatGeobuf;
    # the same geometry names the lake row), measure it in measure_crs, and
    # count the structures inside it. ALLOWED only if it is under
    # TOL_AREA_M2 and has none; everything else stays a FAIL.
    MISSING=$((LAKE_ROWS - TILE_FEATURES))
    MISS_REPORT=$(duckdb -noheader -csv -c "$LAKE_PRELUDE
WITH ids AS (SELECT column0 AS id FROM read_csv('$IDS', header = false, columns = {'column0': 'BIGINT'})),
fg AS (SELECT (row_number() OVER ()) - 1 AS fid, geom FROM ST_Read('$FGB')),
miss AS (SELECT fid, geom FROM fg WHERE fid NOT IN (SELECT id FROM ids)),
hit0 AS (
  SELECT m.fid, l.ar_id, l.g,
         ST_Area(ST_Transform(l.g, '$SILVER_CRS', '$MEASURE_CRS', always_xy := true)) AS area
  FROM miss m
  LEFT JOIN (SELECT \"$TOL_ID_COL\" AS ar_id, geometry AS g FROM $SOURCE $WHERE) l
    ON ST_XMin(l.g) <= ST_XMax(m.geom) AND ST_XMax(l.g) >= ST_XMin(m.geom)
   AND ST_YMin(l.g) <= ST_YMax(m.geom) AND ST_YMax(l.g) >= ST_YMin(m.geom)
   AND ST_Equals(l.g, m.geom)),
hit AS (
  SELECT fid, ar_id, g, area,
         CASE WHEN area < $TOL_AREA_M2
              THEN (SELECT count(*) FROM $TOL_STRUCTURES s WHERE ST_Intersects(hit0.g, s.geometry)) END AS structs
  FROM hit0)
SELECT fid, count(g) AS n_match, coalesce(min(ar_id), '?') AS ar_id, round(max(area), 4) AS area, max(structs) AS structs,
       coalesce(count(g) = 1 AND max(area) < $TOL_AREA_M2 AND max(structs) = 0, false) AS allowed
FROM hit GROUP BY fid ORDER BY fid;")
    NOT_ALLOWED=0
    SEEN=0
    DETAIL=""
    while IFS=',' read -r mfid nmatch arid marea mstructs mallowed; do
      [[ -n "$mfid" ]] || continue
      SEEN=$((SEEN + 1))
      if [[ "$mallowed" == "true" ]]; then
        DETAIL="${DETAIL:+$DETAIL
}ALLOWED  missing at zoom $MAX_ZOOM: $TOL_ID_COL=$arid  area=$marea m2 (under $TOL_AREA_M2 m2), $mstructs structures inside"
      else
        NOT_ALLOWED=$((NOT_ALLOWED + 1))
        if [[ "$nmatch" != "1" ]]; then
          why="matched $nmatch lake rows, not exactly one"
        elif [[ -z "$mstructs" || "$mstructs" == "NULL" ]]; then
          why="area is not under $TOL_AREA_M2 m2"
        else
          why="$mstructs structures inside"
        fi
        DETAIL="${DETAIL:+$DETAIL
}FAIL     missing at zoom $MAX_ZOOM: $TOL_ID_COL=$arid  area=$marea m2  ($why)"
      fi
    done <<< "$MISS_REPORT"
    if [[ "$SEEN" -ne "$MISSING" ]]; then
      echo "FAIL  features at zoom $MAX_ZOOM: $TILE_FEATURES, lake rows: $LAKE_ROWS; could account for $SEEN of $MISSING missing"
      FAIL="${FAIL:+$FAIL, }features"
    elif [[ "$NOT_ALLOWED" -eq 0 ]]; then
      echo "PASS  features at zoom $MAX_ZOOM: $TILE_FEATURES present + $MISSING ALLOWED misses (listed below) = lake rows $LAKE_ROWS"
    else
      echo "FAIL  features at zoom $MAX_ZOOM: $TILE_FEATURES, lake rows: $LAKE_ROWS ($NOT_ALLOWED of $MISSING missing not allowed)"
      FAIL="${FAIL:+$FAIL, }features"
    fi
    [[ -z "$DETAIL" ]] || echo "$DETAIL"
  fi
  SIZE=$(wc -c < "$TMP_OUT" | tr -d ' ')
  if [[ "$SIZE" -lt "$TARGET_BYTES" ]]; then
    echo "PASS  size $(human "$SIZE") ($SIZE bytes) under the card's $TARGET_LABEL"
  else
    echo "FAIL  size $(human "$SIZE") ($SIZE bytes) is not under the card's $TARGET_LABEL"
    FAIL="${FAIL:+$FAIL, }size"
  fi
else
  SIZE=$(wc -c < "$TMP_OUT" | tr -d ' ')
  echo "INFO  size $(human "$SIZE") ($SIZE bytes); the card sets no size target for JSON"
fi

if [[ -n "$FAIL" ]]; then
  echo >&2
  echo "FAILED ($FAIL): $OUT was not replaced." >&2
  exit 1
fi

# ---- 4. Move into place only now ----
mv -f "$TMP_OUT" "$OUT"
echo
echo "Wrote $OUT"
ls -lh "$OUT"
echo "rows=$LAKE_ROWS  layer=$LAYER"
