#!/usr/bin/env bash
# 01_ingest_bronze.sh
# ====================
# Land every bronze layer from its config in configs/, raw: native CRS,
# fields as delivered, no cleaning. Script version of the commands that
# ran with the 01-run-a-pipeline skill (see the first-run notes in each
# config and 01_ingest_bronze/01_ingest_bronze_runbook.md).
#
# Usage (run from the repo root, with duckdb, ogr2ogr, gdal_translate,
# gdalinfo, curl, jq and unzip on your PATH):
#
#   scripts/01_ingest_bronze.sh list
#       Show every layer, its config and how it is landed.
#
#   scripts/01_ingest_bronze.sh all
#       Land every layer in config order. Stops at the first failure.
#
#   scripts/01_ingest_bronze.sh <layer>
#       Land one layer, e.g. census_tracts. <layer> is the config's name.
#
#   scripts/01_ingest_bronze.sh latest
#       List the Overture releases still on S3, the newest one, and the
#       one pinned in config 01. Overture removes old releases; moving
#       the pin is a deliberate edit to config 01, never automatic.
#
#   scripts/01_ingest_bronze.sh themes
#       List the theme/type folders in the Overture release.
#
#   scripts/01_ingest_bronze.sh describe <source>
#       List an Overture source's columns and their types.
#
#   scripts/01_ingest_bronze.sh preview <source>
#       Show an Overture source's first 5 rows.
#
# <source> is an Overture theme/type such as buildings/building, or a
# full path to any remote GeoParquet in single quotes.
#
# Examples:
#   scripts/01_ingest_bronze.sh list
#   scripts/01_ingest_bronze.sh census_tracts
#   scripts/01_ingest_bronze.sh describe places/place
#
# Every layer is replaced safely: the new file is written to data/_tmp/
# and checked (rows > 0; rasters must also open with gdalinfo) before it
# replaces the bronze file. A failure leaves the bronze file untouched
# and moves the layer's temp files to data/_tmp/failed/<timestamp>/ for
# a look; a leftover found when a run starts is moved there too (under
# its own modification time), so one failed night never blocks the
# next. Temp downloads are deleted only after the bronze file is
# replaced. A new file that is byte-identical
# to the existing one is discarded and the old file kept, so its
# modification time only changes when the data does. Each success
# appends date, layer, row count (pixel size for rasters), "unchanged"
# when the file was kept, and native CRS to data/bronze/ingest_bronze.log.
#
# Settings you can change without editing the script:
#   S3_REGION      Region of the Overture S3 bucket (default us-west-2).
#   USGS_API_KEY   If set, sent to the USGS Water Data API (configs 09,
#                  10 and 11) as the X-Api-Key header. If it isn't set in
#                  the environment, the USGS_API_KEY= line of .env in the
#                  repo root is used (only that line is read; .env is
#                  never sourced). Never put it in a config.
#
# Values come from the configs and configs/_aoi.yaml; nothing about a
# source is typed here. Configs 07 and 08 (tool: python) are not run by
# this script; they wait for week 9.

set -euo pipefail

# ---- Settings ----
S3_REGION="${S3_REGION:-us-west-2}"
CONFIG_DIR="configs"
AOI_FILE="${CONFIG_DIR}/_aoi.yaml"
TMP_DIR="data/_tmp"
LOG_FILE="data/bronze/ingest_bronze.log"

# USGS API key: the environment wins; otherwise the USGS_API_KEY= line of
# .env, with surrounding quotes and a trailing CR removed
if [[ -z "${USGS_API_KEY:-}" && -f .env ]]; then
  USGS_API_KEY=$(sed -n 's/^USGS_API_KEY=//p' .env | tail -1 | tr -d '\r')
  USGS_API_KEY="${USGS_API_KEY%\"}"; USGS_API_KEY="${USGS_API_KEY#\"}"
  USGS_API_KEY="${USGS_API_KEY%\'}"; USGS_API_KEY="${USGS_API_KEY#\'}"
fi

# Every download: fail on HTTP errors, follow redirects, retry once on
# any error (connection resets too), no progress meter but errors shown.
# CURL_MAX_TIME, when set (ingest.sh sets it for the nightly run), caps the
# seconds one try may take; unset means no cap, for big hand-run downloads.
CURL=(curl --fail -L -sS --retry 1 --retry-all-errors --retry-delay 10 ${CURL_MAX_TIME:+--max-time "$CURL_MAX_TIME"})

# DuckDB setup for S3 GeoParquet: spatial for geometry, httpfs for S3
SETUP="INSTALL spatial; LOAD spatial; INSTALL httpfs; LOAD httpfs; SET s3_region = '${S3_REGION}';"

usage() {
  # print the header above, from "Usage" to the blank line before set -e
  awk 'NR > 1 && /^#/ { sub(/^# ?/, ""); print; next } NR > 1 { exit }' "$0" >&2
  exit 1
}

die() {
  echo "ERROR: $*" >&2
  exit 1
}

# ---- Reading configs ----
# cfg_value <config> <section> <key> prints one value; use "" as the
# section for top-level keys (name, tool). Inline comments and
# surrounding double quotes are removed; a folded value (key: >) is
# joined into one line.
cfg_value() {
  awk -v sec="$2" -v key="$3" '
    function trim(s) { gsub(/^[ \t]+|[ \t]+$/, "", s); return s }
    function indent(s) { match(s, /^ */); return RLENGTH }
    folding {
      if (trim($0) == "" || indent($0) > key_indent) {
        if (trim($0) != "") out = (out == "" ? "" : out " ") trim($0)
        next
      }
      print out; done = 1; exit
    }
    /^[^ \t#]/ { cur = $0; sub(/:.*/, "", cur) }
    {
      ind = indent($0)
      if ((sec == "" && ind == 0) || (sec != "" && cur == sec && ind == 2)) {
        line = trim($0)
        if (index(line, key ":") == 1) {
          val = substr(line, length(key) + 2)
          sub(/[ \t]+#.*$/, "", val)
          val = trim(val)
          if (val == ">" || val == "|") { folding = 1; key_indent = ind; next }
          if (val ~ /^".*"$/) val = substr(val, 2, length(val) - 2)
          print val; done = 1; exit
        }
      }
    }
    END { if (folding && !done) print out }
  ' "$1"
}

# Same as cfg_value, but a missing value is an error
cfg_require() {
  local val
  val=$(cfg_value "$1" "$2" "$3")
  [[ -n "$val" ]] || die "$1 has no ${2:+$2.}$3"
  echo "$val"
}

# Read one AOI value from configs/_aoi.yaml (first number after the key)
aoi_value() {
  awk -v key="$1" '$1 == key":" { print $2; exit }' "$AOI_FILE"
}

# The county FIPS codes in _aoi.yaml's county_fips list, space-separated
aoi_counties() {
  sed -n 's/^county_fips:[^[]*\[\(.*\)\].*/\1/p' "$AOI_FILE" | tr -d "\"' " | tr ',' ' '
}

# Replace {state_fips}, {county_fips} ('44001','44003',...) and
# {county_fips3} ('001','003',...) in a config value with the codes in
# _aoi.yaml. A {token} left over is an error.
expand_aoi_tokens() {
  local text="$1" state abbr fips list5="" list3=""
  state=$(aoi_value state_fips | tr -d '"')
  abbr=$(aoi_value state_abbr | tr -d '"')
  for fips in $(aoi_counties); do
    [[ "$fips" =~ ^[0-9]{5}$ ]] || die "$AOI_FILE: county_fips entry '$fips' is not 5 digits"
    list5+="${list5:+,}'${fips}'"
    list3+="${list3:+,}'${fips:2}'"
  done
  [[ "$text" != *"{state_fips}"* || -n "$state" ]] || die "$AOI_FILE has no state_fips"
  [[ "$text" != *"{county_fips"* || -n "$list5" ]] || die "$AOI_FILE has no county_fips"
  [[ "$text" != *"{state_abbr}"* || -n "$abbr" ]] || die "$AOI_FILE has no state_abbr"
  text=${text//\{state_fips\}/$state}
  text=${text//\{state_abbr\}/$abbr}
  text=${text//\{county_fips3\}/$list3}
  text=${text//\{county_fips\}/$list5}
  if [[ "$text" =~ \{[A-Za-z_0-9]+\} ]]; then
    die "Unresolved token ${BASH_REMATCH[0]} in: $text"
  fi
  echo "$text"
}

# The config whose name: is <layer>, or nothing
config_for() {
  local cfg
  for cfg in "$CONFIG_DIR"/[0-9]*.yaml; do
    if [[ "$(cfg_value "$cfg" "" name)" == "$1" ]]; then
      echo "$cfg"
      return
    fi
  done
}

# Configs that set filter.bbox: aoi must get the AOI, not something else
require_aoi_bbox() {
  local bbox
  bbox=$(cfg_value "$1" filter bbox)
  [[ "$bbox" == "aoi" ]] || die "$1: filter.bbox is '$bbox'; this method expects 'aoi'"
}

# ---- Shared steps ----

# Temp files from a failed run are moved to data/_tmp/failed/<timestamp>/,
# never deleted and never left in the way: the evidence is kept and the
# next run starts clean. TRACKED holds the current layer's temp paths.
FAILED_DIR="${TMP_DIR}/failed"
TRACKED=()

# move_to_failed <stamp> <file>: move one file to data/_tmp/failed/<stamp>/
move_to_failed() {
  local dest="${FAILED_DIR}/$1"
  mkdir -p "$dest"
  [[ ! -e "${dest}/$(basename "$2")" ]] || die "Cannot move $2: ${dest}/$(basename "$2") already exists"
  mv "$2" "${dest}/"
  echo "Moved $2 to ${dest}/"
}

# claim_temp <files...>: the current layer is about to write these paths.
# A file already there is a leftover from a failed run: move it to
# failed/, stamped with its modification time, and carry on.
claim_temp() {
  local f
  for f in "$@"; do
    if [[ -e "$f" ]]; then
      echo "Leftover from a failed run: $f"
      move_to_failed "$(stat -f %Sm -t %Y%m%d_%H%M%S "$f")" "$f"
    fi
    TRACKED+=("$f")
  done
}

# show_head <file>: size, type and first 2000 bytes of a download that
# isn't what was expected, so the error page shows up in the log
show_head() {
  echo "$1: $(wc -c < "$1" | tr -d ' ') bytes, $(file -b "$1"). First 2000 bytes:" >&2
  head -c 2000 "$1" >&2
  echo >&2
}

download() {
  local url="$1" dest="$2"
  claim_temp "$dest"
  echo "Downloading $url"
  echo "         to $dest"
  "${CURL[@]}" -o "$dest" "$url"
}

count_rows() {
  duckdb -noheader -list -c "SELECT count(*) FROM read_parquet('$1');"
}

# Checks a new vector/table file, replaces bronze, deletes temp downloads,
# and logs. Usage: finish_vector <layer> <config> <tmp file> <bronze file> [downloads...]
finish_vector() {
  local layer="$1" cfg="$2" tmp="$3" out="$4"
  shift 4
  local rows
  rows=$(count_rows "$tmp")
  [[ "$rows" =~ ^[0-9]+$ && "$rows" -gt 0 ]] || die "$tmp has no rows (got '$rows'); bronze file left untouched"
  replace_and_log "$layer" "$cfg" "$tmp" "$out" "rows=${rows}" "$@"
}

# Usage: replace_and_log <layer> <config> <tmp> <bronze> <count> [downloads...]
replace_and_log() {
  local layer="$1" cfg="$2" tmp="$3" out="$4" count="$5" status=""
  shift 5
  mkdir -p "$(dirname "$out")"
  # Byte-identical to the current bronze file: keep the old file (and its
  # modification time, so 02_optimize_silver.sh --if-changed skips it)
  if [[ -f "$out" ]] && cmp -s "$tmp" "$out"; then
    rm -f "$tmp"
    echo "Unchanged: $tmp is byte-identical to $out; kept the existing file"
    status="  unchanged"
  else
    mv -f "$tmp" "$out"
    echo "Replaced $out"
  fi
  if [[ $# -gt 0 ]]; then
    rm -f "$@"
    echo "Deleted temp download(s): $*"
  fi
  local native
  native=$(cfg_value "$cfg" crs native)
  echo "$(date '+%Y-%m-%d %H:%M:%S')  ${layer}  ${count}${status}  native=${native:-none}  config=${cfg}${LOG_NOTE:+  $LOG_NOTE}" | tee -a "$LOG_FILE"
  CURRENT_LAYER=""; LOG_NOTE=""
}

# Bronze output path, and the temp path it is written to first
bronze_path() {
  local dir file
  dir=$(cfg_require "$1" output dir)
  file=$(cfg_require "$1" output file)
  echo "${dir}/${file}"
}
tmp_path()    { echo "${TMP_DIR}/$(basename "$1")"; }

# ---- One function per method ----
# Each reads its values from the config and the AOI, writes to data/_tmp/,
# then calls finish_vector or replace_and_log.

# 01: remote GeoParquet with a bbox struct, filtered to the AOI in DuckDB
land_duckdb_s3() {
  local layer="$1" cfg="$2" url out tmp
  url=$(cfg_require "$cfg" source url)
  require_release "$url" "$cfg"
  require_aoi_bbox "$cfg"
  out=$(bronze_path "$cfg"); tmp=$(tmp_path "$out")
  claim_temp "$tmp"
  duckdb -c "$SETUP
    COPY (
      SELECT *
      FROM read_parquet('${url}', hive_partitioning = true)
      WHERE bbox.xmin > ${WEST}  AND bbox.xmax < ${EAST}
        AND bbox.ymin > ${SOUTH} AND bbox.ymax < ${NORTH}
      ORDER BY id
    ) TO '${tmp}' (FORMAT parquet, COMPRESSION zstd);"
  finish_vector "$layer" "$cfg" "$tmp" "$out"
}

# General: a ZIP with a File Geodatabase inside. The ZIP is downloaded first
# with the download helper (some servers mishandle HTTP range requests, so
# streaming it with /vsicurl/ can fail); source.gdb_path is the .gdb folder
# inside the ZIP. Not wired to a layer: add the layer's line to method_for
# when you add its config.
land_zip_gdb() {
  local layer="$1" cfg="$2" url gdb src_layer zip out tmp
  url=$(cfg_require "$cfg" source url)
  gdb=$(cfg_require "$cfg" source gdb_path)
  src_layer=$(cfg_require "$cfg" source layer)
  out=$(bronze_path "$cfg"); tmp=$(tmp_path "$out")
  zip="${TMP_DIR}/$(basename "$url")"
  claim_temp "$tmp"
  download "$url" "$zip"
  ogr2ogr -f Parquet "$tmp" "/vsizip/${zip}/${gdb}" "$src_layer" \
    -lco COMPRESSION=ZSTD
  finish_vector "$layer" "$cfg" "$tmp" "$out" "$zip"
}

# 03: one county ZIP per county_fips in _aoi.yaml; source.url holds {fips}.
# Each portal URL redirects to a dated ZIP with no .zip in its own path.
# All ZIPs download first; each county's layer goes to its own temp
# Parquet; one DuckDB UNION ALL then writes the bronze file, after checking
# that the columns match and FLD_AR_ID is never NULL or shared between
# counties. Any failure leaves the bronze file untouched.
land_fema() {
  local layer="$1" cfg="$2" url shp src_layer out tmp fips fips_list county_url
  local part final zip ptmp spatial cols="" union="" ids="" bad nulls cross dup_n dup_ids n
  local zips=() parts=()
  url=$(cfg_require "$cfg" source url)
  shp=$(cfg_require "$cfg" source shp_path)
  src_layer=$(cfg_require "$cfg" source layer)
  [[ "$url" == *"{fips}"* ]] || die "$cfg: source.url has no {fips} placeholder"
  fips_list=$(aoi_counties)
  [[ -n "$fips_list" ]] || die "$AOI_FILE has no county_fips"
  out=$(bronze_path "$cfg"); tmp=$(tmp_path "$out")
  spatial="INSTALL spatial; LOAD spatial;"
  claim_temp "$tmp"

  # 1. Download every county ZIP before converting anything
  for fips in $fips_list; do
    county_url=$(sed "s/{fips}/${fips}/" <<<"$url")
    part="${TMP_DIR}/${layer}_${fips}.download"
    claim_temp "$part"
    echo "Downloading $county_url"
    final=$("${CURL[@]}" -o "$part" -w '%{url_effective}' "$county_url")
    final="${final%%\?*}"
    zip="${TMP_DIR}/$(basename "$final")"
    if [[ "$zip" != *.zip ]]; then
      show_head "$part"
      die "FEMA redirected to '$final', not a .zip"
    fi
    claim_temp "$zip"
    mv "$part" "$zip"
    echo "Saved as $zip"
    if ! unzip -tq "$zip" > /dev/null; then
      show_head "$zip"
      die "$zip is not a valid ZIP"
    fi
    zips+=("$zip")
  done

  # 2. Each county's layer to its own temp Parquet
  for zip in "${zips[@]}"; do
    ptmp="${TMP_DIR}/${layer}_$(basename "$zip" .zip).parquet"
    claim_temp "$ptmp"
    ogr2ogr -f Parquet "$ptmp" "/vsizip/${zip}/${shp}" "$src_layer" \
      -lco COMPRESSION=ZSTD
    parts+=("$ptmp")
    echo "$ptmp: $(count_rows "$ptmp") rows"
  done
  n=${#parts[@]}

  # 3. Same columns (name and type) in every county; FLD_AR_ID never NULL
  # and never in more than one county. Fails before bronze is touched.
  for ptmp in "${parts[@]}"; do
    cols+="${cols:+ UNION ALL }SELECT column_name, column_type FROM (DESCRIBE SELECT * FROM read_parquet('${ptmp}'))"
    union+="${union:+ UNION ALL BY NAME }SELECT * FROM read_parquet('${ptmp}')"
    ids+="${ids:+ UNION ALL }SELECT FLD_AR_ID, '${ptmp}' AS county FROM read_parquet('${ptmp}')"
  done
  bad=$(duckdb -noheader -list -c "${spatial}
    SELECT column_name || ' ' || column_type || ': in ' || count(*) || ' of ${n} counties'
    FROM (${cols}) GROUP BY column_name, column_type HAVING count(*) <> ${n};")
  [[ -z "$bad" ]] || die "County files differ in columns:"$'\n'"$bad"
  # A repeat within one county passes (bronze stays raw, both rows kept);
  # it is printed and added to the log line.
  nulls=$(duckdb -noheader -list -c "SELECT count(*) FROM (${ids}) WHERE FLD_AR_ID IS NULL;")
  [[ "$nulls" =~ ^[0-9]+$ && "$nulls" -eq 0 ]] || die "FLD_AR_ID is NULL in ${nulls} rows"
  cross=$(duckdb -noheader -list -c "
    SELECT coalesce(string_agg(FLD_AR_ID, ', '), '') FROM (
      SELECT FLD_AR_ID FROM (${ids}) GROUP BY FLD_AR_ID HAVING count(DISTINCT county) > 1);")
  [[ -z "$cross" ]] || die "FLD_AR_ID appears in more than one county: ${cross}"
  dup_n=$(duckdb -noheader -list -c "
    SELECT count(*) FROM (SELECT 1 FROM (${ids}) GROUP BY FLD_AR_ID, county HAVING count(*) > 1);")
  dup_ids=$(duckdb -noheader -list -c "
    SELECT coalesce(string_agg(FLD_AR_ID || ' x' || n, ', '), '') FROM (
      SELECT FLD_AR_ID, count(*) AS n FROM (${ids}) GROUP BY FLD_AR_ID, county HAVING count(*) > 1);")
  echo "FLD_AR_ID: never NULL, none shared between counties; columns match"
  if [[ "$dup_n" -gt 0 ]]; then
    echo "FLD_AR_ID repeated within one county (both rows kept in bronze): ${dup_n} IDs: ${dup_ids}"
    LOG_NOTE="dup_ids_within_county=${dup_n} [${dup_ids}]"
  fi

  # 4. Combine into the temp file; the usual checks and safe replace follow
  duckdb -c "${spatial}
    COPY (${union}) TO '${tmp}' (FORMAT parquet, COMPRESSION zstd);"
  finish_vector "$layer" "$cfg" "$tmp" "$out" "${zips[@]}" "${parts[@]}"
}

# 04, 06: zipped shapefile read in place over HTTP, attribute filter
land_vsizip_where() {
  local layer="$1" cfg="$2" url src_layer where out tmp
  url=$(expand_aoi_tokens "$(cfg_require "$cfg" source url)")
  src_layer=$(expand_aoi_tokens "$(cfg_require "$cfg" source layer)")
  where=$(expand_aoi_tokens "$(cfg_require "$cfg" filter where)")
  out=$(bronze_path "$cfg"); tmp=$(tmp_path "$out")
  claim_temp "$tmp"
  ogr2ogr -f Parquet "$tmp" "/vsizip//vsicurl/${url}" "$src_layer" \
    -where "$where" \
    -lco COMPRESSION=ZSTD
  finish_vector "$layer" "$cfg" "$tmp" "$out"
}

# 05: Excel sheet downloaded first, filtered in DuckDB; table, no geometry
land_xlsx() {
  local layer="$1" cfg="$2" url sheet where xlsx out tmp
  url=$(cfg_require "$cfg" source url)
  sheet=$(cfg_require "$cfg" source sheet)
  where=$(expand_aoi_tokens "$(cfg_require "$cfg" filter where)")
  out=$(bronze_path "$cfg"); tmp=$(tmp_path "$out")
  xlsx="${TMP_DIR}/$(basename "$url")"
  claim_temp "$tmp"
  download "$url" "$xlsx"
  duckdb -c "INSTALL excel; LOAD excel;
    COPY (
      SELECT *
      FROM read_xlsx('${xlsx}', sheet = '${sheet}')
      WHERE ${where}
    ) TO '${tmp}' (FORMAT parquet, COMPRESSION zstd);"
  finish_vector "$layer" "$cfg" "$tmp" "$out" "$xlsx"
}

# 09, 10: USGS Water Data OGC API through GDAL's OAPIF driver, AOI as
# -spat; 10 drops geometry (-nlt NONE, see its notes)
land_oapif() {
  local layer="$1" cfg="$2" url src_layer where out tmp
  url=$(cfg_require "$cfg" source url)
  src_layer=$(cfg_require "$cfg" source layer)
  where=$(cfg_require "$cfg" filter where)
  require_aoi_bbox "$cfg"
  out=$(bronze_path "$cfg"); tmp=$(tmp_path "$out")
  claim_temp "$tmp"
  local extra=()
  if [[ "$(cfg_value "$cfg" output format)" == "parquet" ]]; then
    extra=(-nlt NONE)   # table output: geometry dropped at landing
  fi
  if [[ -n "${USGS_API_KEY:-}" ]]; then
    echo "Using USGS_API_KEY"
    export GDAL_HTTP_HEADERS="X-Api-Key: ${USGS_API_KEY}"
  fi
  ogr2ogr -f Parquet "$tmp" "OAPIF:${url}" "$src_layer" \
    -spat "$WEST" "$SOUTH" "$EAST" "$NORTH" \
    -where "$where" \
    ${extra[@]+"${extra[@]}"} \
    -lco COMPRESSION=ZSTD
  unset GDAL_HTTP_HEADERS
  finish_vector "$layer" "$cfg" "$tmp" "$out"
}

# 11: USGS daily values from the OGC API items URL, read as plain GeoJSON
# (not OAPIF: it can't send these filters; see the config notes). No
# bronze file yet: one request per year per parameter from the start of
# filter.datetime to today. Otherwise: one request per parameter for the
# last refresh_window_days, merged into bronze on (time_series_id, time).
# If the config's start is earlier than the oldest day in bronze, the
# missing years are backfilled (one request per year per parameter) in
# the same run; a backfill that finds no older rows fails the run, since
# the start is then earlier than any data the API has.
# Any response with a "next" link fails the run (rows would be missing).

# year_ranges <start> <end>: one "year|start|end" line per calendar year
year_ranges() {
  local s="$1" e="$2" y first last ys ye
  first="${s%%-*}"; last="${e%%-*}"
  for (( y = first; y <= last; y++ )); do
    ys="${y}-01-01"; ye="${y}-12-31"
    if [[ $y -eq $first ]]; then ys="$s"; fi
    if [[ $y -eq $last ]]; then ye="$e"; fi
    echo "${y}|${ys}|${ye}"
  done
}

land_usgs_daily() {
  local layer="$1" cfg="$2" url codes limit range start window out tmp today
  url=$(cfg_require "$cfg" source url)
  codes=$(cfg_require "$cfg" source parameter_code)
  limit=$(cfg_require "$cfg" source limit)
  range=$(cfg_require "$cfg" filter datetime)
  window=$(cfg_require "$cfg" filter refresh_window_days)
  require_aoi_bbox "$cfg"
  start="${range%%/*}"
  [[ "${range#*/}" == ".." ]] || die "$cfg: filter.datetime must have an open end (start/..); got $range"
  [[ "$start" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}$ ]] || die "$cfg: filter.datetime start is not YYYY-MM-DD: $start"
  [[ "$window" =~ ^[0-9]+$ ]] || die "$cfg: filter.refresh_window_days is not a number: $window"
  out=$(bronze_path "$cfg"); tmp=$(tmp_path "$out")
  today=$(date +%F)
  claim_temp "$tmp"

  # Date ranges to request, as label|start|end
  local ranges=() line s e oldest="" last
  if [[ -f "$out" ]]; then
    oldest=$(duckdb -noheader -list -c "SELECT min(time) FROM read_parquet('${out}');")
    [[ "$oldest" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}$ ]] || die "Could not read the oldest day in $out (got '$oldest')"
    if [[ "$start" < "$oldest" ]]; then
      last=$(date -j -v-1d -f %F "$oldest" +%F)
      echo "Backfilling ${start} to ${last} (config start is earlier than the oldest bronze day, ${oldest})"
      while IFS= read -r line; do ranges+=("$line"); done < <(year_ranges "$start" "$last")
    else
      oldest=""   # nothing to backfill
    fi
    s=$(date -v-"${window}"d +%F)
    echo "Refreshing the last ${window} days (${s} to ${today})"
    ranges+=("window|${s}|${today}")
  else
    echo "No bronze file: full download from ${start} to ${today}"
    while IFS= read -r line; do ranges+=("$line"); done < <(year_ranges "$start" "$today")
  fi

  # One request per range per parameter, each converted to its own piece
  local pieces=() downloads=() r label code json piece
  for r in "${ranges[@]}"; do
    IFS='|' read -r label s e <<<"$r"
    for code in ${codes//,/ }; do
      json="${TMP_DIR}/${layer}_${label}_${code}.json"
      piece="${TMP_DIR}/${layer}_${label}_${code}.parquet"
      claim_temp "$json" "$piece"
      echo "Downloading parameter ${code}, ${s} to ${e}"
      usgs_curl "${url}?f=json&limit=${limit}&bbox=${WEST},${SOUTH},${EAST},${NORTH}&parameter_code=${code}&datetime=${s}/${e}" "$json"
      downloads+=("$json")
      [[ "$(jq '[.links[]?.rel] | index("next") != null' "$json")" == "false" ]] \
        || die "$json has a \"next\" link: more than ${limit} rows in one request, so rows would be missing. Bronze file left untouched."
      ogr2ogr -f Parquet "$piece" "GeoJSON:${json}" -nlt NONE \
        -oo DATE_AS_STRING=YES -oo ARRAY_AS_STRING=YES \
        -lco COMPRESSION=ZSTD
      downloads+=("$piece")
      pieces+=("'${piece}'")
    done
  done

  # Merge into the temp output; ordered by the key so identical data
  # writes identical bytes
  local list
  list=$(IFS=,; echo "${pieces[*]}")

  # The merge below only protects old rows from new ones. A NULL key never
  # matches in the anti-join, and a duplicate key inside the download goes
  # in twice. Fail loudly on either, with the keys, before bronze is touched.
  # Nothing is deduplicated here.
  local bad
  bad=$(duckdb -noheader -list -c "SELECT count(*) FROM read_parquet([${list}], union_by_name = true) WHERE time_series_id IS NULL OR time IS NULL;")
  [[ "$bad" =~ ^[0-9]+$ ]] || die "Could not count NULL keys in the download (got '$bad')"
  if [[ "$bad" -gt 0 ]]; then
    echo "${bad} downloaded rows have a NULL time_series_id or time. First 20:" >&2
    duckdb -c "SELECT time_series_id, time FROM read_parquet([${list}], union_by_name = true) WHERE time_series_id IS NULL OR time IS NULL LIMIT 20;" >&2
    die "The download has NULL (time_series_id, time) keys. Bronze file left untouched."
  fi
  bad=$(duckdb -noheader -list -c "SELECT count(*) FROM (SELECT 1 FROM read_parquet([${list}], union_by_name = true) GROUP BY time_series_id, time HAVING count(*) > 1);")
  [[ "$bad" =~ ^[0-9]+$ ]] || die "Could not count duplicate keys in the download (got '$bad')"
  if [[ "$bad" -gt 0 ]]; then
    echo "${bad} (time_series_id, time) keys appear more than once in the download. First 20:" >&2
    duckdb -c "SELECT time_series_id, time, count(*) AS n FROM read_parquet([${list}], union_by_name = true) GROUP BY time_series_id, time HAVING count(*) > 1 ORDER BY n DESC, time_series_id, time LIMIT 20;" >&2
    die "The download has duplicate (time_series_id, time) keys. Bronze file left untouched."
  fi

  if [[ -f "$out" ]]; then
    duckdb -c "COPY (
      WITH new AS (SELECT * FROM read_parquet([${list}], union_by_name = true))
      SELECT * FROM (
        SELECT o.* FROM read_parquet('${out}') AS o
        ANTI JOIN new AS n ON o.time_series_id = n.time_series_id AND o.time = n.time
        UNION ALL BY NAME
        SELECT * FROM new
      )
      ORDER BY time_series_id, time
    ) TO '${tmp}' (FORMAT parquet, COMPRESSION zstd);"
  else
    duckdb -c "COPY (
      SELECT * FROM read_parquet([${list}], union_by_name = true)
      ORDER BY time_series_id, time
    ) TO '${tmp}' (FORMAT parquet, COMPRESSION zstd);"
  fi

  # A backfill must reach further back than bronze did; if it found
  # nothing older, every night would re-request the same empty years
  if [[ -n "$oldest" ]]; then
    local older
    older=$(duckdb -noheader -list -c "SELECT count(*) FROM read_parquet('${tmp}') WHERE time < '${oldest}';")
    echo "Backfill added ${older} rows before ${oldest}"
    [[ "$older" -gt 0 ]] \
      || die "Backfill found no rows before ${oldest}: the config start ${start} is earlier than any data the API returns. Move filter.datetime's start in $cfg to ${oldest}. Bronze file left untouched."
  fi
  finish_vector "$layer" "$cfg" "$tmp" "$out" "${downloads[@]}"
}

# curl for the USGS API: the key, if there is one, is read by curl as a
# header from stdin, so it never appears in a URL or the process list
usgs_curl() {
  local url="$1" dest="$2"
  if [[ -n "${USGS_API_KEY:-}" ]]; then
    printf 'X-Api-Key: %s\n' "$USGS_API_KEY" | "${CURL[@]}" -sS -H @- -o "$dest" "$url"
  else
    "${CURL[@]}" -sS -o "$dest" "$url"
  fi
}

# 12: NSI API, AOI as a closed lon,lat ring; the server rejects HEAD, so
# curl the feature stream first, then read it as GeoJSONSeq
land_nsi() {
  local layer="$1" cfg="$2" url ring geojsonl out tmp
  url=$(cfg_require "$cfg" source url)
  require_aoi_bbox "$cfg"
  out=$(bronze_path "$cfg"); tmp=$(tmp_path "$out")
  ring="${WEST},${SOUTH},${EAST},${SOUTH},${EAST},${NORTH},${WEST},${NORTH},${WEST},${SOUTH}"
  geojsonl="${TMP_DIR}/${layer}.geojsonl"
  claim_temp "$tmp"
  download "${url}?bbox=${ring}&fmt=fs" "$geojsonl"
  ogr2ogr -f Parquet "$tmp" "GeoJSONSeq:${geojsonl}" \
    -lco COMPRESSION=ZSTD
  finish_vector "$layer" "$cfg" "$tmp" "$out" "$geojsonl"
}

# 13: ArcGIS REST query, AOI as an envelope in the URL, read as ESRIJSON
land_esrijson() {
  local layer="$1" cfg="$2" url query out tmp page_size order_by expected got
  url=$(cfg_require "$cfg" source url)
  page_size=$(cfg_require "$cfg" source page_size)
  [[ "$page_size" =~ ^[1-9][0-9]*$ ]] || die "$cfg: source.page_size '$page_size' is not a positive integer"
  order_by=$(cfg_require "$cfg" source order_by)
  require_aoi_bbox "$cfg"
  out=$(bronze_path "$cfg"); tmp=$(tmp_path "$out")
  query="where=1=1&geometry=${WEST},${SOUTH},${EAST},${NORTH}&geometryType=esriGeometryEnvelope&inSR=4326&spatialRel=esriSpatialRelIntersects"
  # How many features the service says match, to prove paging got them all
  expected=$("${CURL[@]}" "${url}?${query}&returnCountOnly=true&f=json" | jq -r '.count')
  [[ "$expected" =~ ^[0-9]+$ ]] || die "the service gave no count for the AOI envelope (got '$expected')"
  claim_temp "$tmp"
  ogr2ogr -f Parquet "$tmp" "ESRIJSON:${url}?${query}&outSR=4326&outFields=*&orderByFields=${order_by// /+}&resultRecordCount=${page_size}&f=json" \
    --config GDAL_HTTP_MAX_RETRY 3 --config GDAL_HTTP_RETRY_DELAY 10 \
    -oo FEATURE_SERVER_PAGING=YES -lco COMPRESSION=ZSTD
  got=$(count_rows "$tmp")
  [[ "$got" == "$expected" ]] || die "landed $got rows but the service reports $expected; bronze file left untouched"
  finish_vector "$layer" "$cfg" "$tmp" "$out"
}

# 16: ArcGIS REST query by attribute (filter.where, with AOI tokens), paged
# by id ranges, not by offset: each request asks for
#   (where) AND <id field> > <last id seen>, ordered by the id field,
# page_size rows, and the script sleeps page_pause_seconds between
# requests. Every request goes through ${CURL[@]} (same retry and
# CURL_MAX_TIME cap as the other downloads). Each page is saved, read as
# ESRIJSON into its own Parquet part, and the parts are combined in DuckDB.
land_arcgis_paged() {
  local layer="$1" cfg="$2" url page_size pause order_by oid where expected got
  local out tmp page ptmp count last=0 newest more n=0 list=""
  local pages=() parts=()
  url=$(cfg_require "$cfg" source url)
  page_size=$(cfg_require "$cfg" source page_size)
  [[ "$page_size" =~ ^[1-9][0-9]*$ ]] || die "$cfg: source.page_size '$page_size' is not a positive integer"
  pause=$(cfg_require "$cfg" source page_pause_seconds)
  [[ "$pause" =~ ^[0-9]+$ ]] || die "$cfg: source.page_pause_seconds '$pause' is not a whole number"
  order_by=$(cfg_require "$cfg" source order_by)
  [[ "$order_by" =~ ^([A-Za-z_][A-Za-z_0-9]*)\ ASC$ ]] \
    || die "$cfg: source.order_by '$order_by' must be '<id field> ASC' to page by id ranges"
  oid="${BASH_REMATCH[1]}"
  [[ "$(cfg_value "$cfg" filter bbox)" == "none" ]] || die "$cfg: this method filters by filter.where, so filter.bbox must be 'none'"
  where=$(expand_aoi_tokens "$(cfg_require "$cfg" filter where)")
  out=$(bronze_path "$cfg"); tmp=$(tmp_path "$out")

  # How many features the service says match, to prove paging got them all
  expected=$("${CURL[@]}" "$url" --data-urlencode "where=${where}" \
    --data-urlencode "returnCountOnly=true" --data-urlencode "f=json" | jq -r '.count')
  [[ "$expected" =~ ^[0-9]+$ ]] || die "the service gave no count for: ${where} (got '${expected}')"
  echo "Service reports ${expected} features for: ${where}"

  claim_temp "$tmp"
  while :; do
    n=$((n + 1))
    page=$(printf '%s/%s_page_%04d.json' "$TMP_DIR" "$layer" "$n")
    ptmp="${page%.json}.parquet"
    claim_temp "$page" "$ptmp"
    "${CURL[@]}" -o "$page" "$url" \
      --data-urlencode "where=(${where}) AND ${oid} > ${last}" \
      --data-urlencode "outFields=*" --data-urlencode "outSR=4326" \
      --data-urlencode "orderByFields=${oid} ASC" \
      --data-urlencode "resultRecordCount=${page_size}" \
      --data-urlencode "f=json"
    # ArcGIS reports errors inside an HTTP 200 body
    if ! jq -e 'has("features")' "$page" > /dev/null; then
      show_head "$page"
      die "page ${n}: the service sent no features"
    fi
    count=$(jq '.features | length' "$page")
    if [[ "$count" -eq 0 ]]; then rm -f "$page"; break; fi
    newest=$(jq -r --arg f "$oid" '[.features[].attributes[$f]] | max' "$page")
    [[ "$newest" =~ ^[0-9]+$ && "$newest" -gt "$last" ]] || die "page ${n}: ${oid} did not advance past ${last} (got '${newest}')"
    more=$(jq -r '.exceededTransferLimit // false' "$page")
    ogr2ogr -f Parquet "$ptmp" "ESRIJSON:${page}" -lco COMPRESSION=ZSTD
    pages+=("$page"); parts+=("$ptmp"); list+="${list:+,}'${ptmp}'"
    last="$newest"
    echo "Page ${n}: ${count} features, ${oid} up to ${last}"
    # Fewer rows than asked and no transfer-limit flag: that was the last page
    [[ "$count" -ge "$page_size" || "$more" == "true" ]] || break
    sleep "$pause"
  done
  [[ ${#parts[@]} -gt 0 ]] || die "the service returned no features for: ${where}"

  duckdb -c "INSTALL spatial; LOAD spatial;
    COPY (SELECT * FROM read_parquet([${list}], union_by_name = true))
    TO '${tmp}' (FORMAT parquet, COMPRESSION zstd);"
  got=$(count_rows "$tmp")
  [[ "$got" == "$expected" ]] || die "landed $got rows but the service reports $expected; bronze file left untouched"
  finish_vector "$layer" "$cfg" "$tmp" "$out" "${pages[@]}" "${parts[@]}"
}

# The dataset's lastDataSetRefresh from OpenFEMA's metadata (exactly one record)
openfema_refresh() {
  local json
  json=$("${CURL[@]}" -G "$1" --data-urlencode "\$filter=name eq '$2' and version eq $3" \
    --data-urlencode '$select=name,version,lastDataSetRefresh')
  jq -er '.OpenFemaDataSets | if length == 1 then .[0].lastDataSetRefresh else error("not one record") end' <<<"$json" \
    || die "OpenFEMA metadata did not give exactly one record for $2 v$3"
}

# openfema_count <url> <filter> <field>: the API's own count for a filter
openfema_count() {
  "${CURL[@]}" -G "$1" --data-urlencode "\$filter=$2" --data-urlencode '$top=1' \
    --data-urlencode "\$select=$3" --data-urlencode '$inlinecount=allpages' | jq -r '.metadata.count'
}

# openfema_edge <url> <where> <field> <asc|desc> <dataset>: the first or last non-null value
openfema_edge() {
  "${CURL[@]}" -G "$1" --data-urlencode "\$filter=($2) and $3 ne null" --data-urlencode "\$orderby=$3 $4" \
    --data-urlencode '$top=1' --data-urlencode "\$select=$3" | jq -r --arg d "$5" --arg f "$3" '.[$d][0][$f]'
}

# 19, 20: OpenFEMA API, paged by id ranges like land_arcgis_paged. Skipped when
# the dataset's lastDataSetRefresh equals the value recorded at the last landing.
land_openfema_paged() {
  local layer="$1" cfg="$2" url meta_url dataset version page_size pause order_by idf where
  local out tmp seen refresh before again expected got page count last=0 newest n=0 list cols
  local count_by pieces="" bad y y1 y2 c
  local pages=()
  url=$(cfg_require "$cfg" source url)
  meta_url=$(cfg_require "$cfg" source metadata_url)
  dataset=$(cfg_require "$cfg" source dataset)
  version=$(cfg_require "$cfg" source version)
  [[ "$version" =~ ^[0-9]+$ ]] || die "$cfg: source.version '$version' is not a number"
  page_size=$(cfg_require "$cfg" source page_size)
  [[ "$page_size" =~ ^[1-9][0-9]*$ ]] || die "$cfg: source.page_size '$page_size' is not a positive integer"
  pause=$(cfg_require "$cfg" source page_pause_seconds)
  [[ "$pause" =~ ^[0-9]+$ ]] || die "$cfg: source.page_pause_seconds '$pause' is not a whole number"
  order_by=$(cfg_require "$cfg" source order_by)
  [[ "$order_by" =~ ^([A-Za-z_][A-Za-z_0-9]*)\ ASC$ ]] \
    || die "$cfg: source.order_by '$order_by' must be '<id field> ASC' to page by id ranges"
  idf="${BASH_REMATCH[1]}"
  [[ "$(cfg_value "$cfg" filter bbox)" == "none" ]] || die "$cfg: this method filters by filter.where, so filter.bbox must be 'none'"
  where=$(expand_aoi_tokens "$(cfg_require "$cfg" filter where)")
  out=$(bronze_path "$cfg"); tmp=$(tmp_path "$out")
  seen="${out%.parquet}.source_refresh"

  # Nightly skip: has FEMA refreshed the dataset since the last landing?
  refresh=$(openfema_refresh "$meta_url" "$dataset" "$version")
  before=$(cat "$seen" 2>/dev/null || true)
  if [[ -f "$out" && "$before" == "$refresh" ]]; then
    echo "Skipped: FEMA last refreshed ${dataset} on ${refresh}, the same as the last landing. Bronze kept; nothing downloaded."
    echo "$(date '+%Y-%m-%d %H:%M:%S')  ${layer}  skipped  source_refresh=${refresh}  config=${cfg}" | tee -a "$LOG_FILE"
    CURRENT_LAYER=""
    return 0
  fi
  echo "Landing: FEMA last refreshed ${dataset} on ${refresh} (last landing: ${before:-none})"

  # Completeness: how many records the API says match, to prove paging got everything
  count_by=$(cfg_value "$cfg" source count_by)
  if [[ -z "$count_by" ]]; then
    expected=$(openfema_count "$url" "$where" "$idf")
    [[ "$expected" =~ ^[0-9]+$ && "$expected" -gt 0 ]] || die "OpenFEMA gave no count for: ${where} (got '${expected}')"
  else
    # One count over the whole dataset can time out, so count in pieces: one
    # per year of ${count_by} (first and last year from the API), plus the rows
    # with no date. They are summed here and compared piece by piece below.
    pieces="${TMP_DIR}/${layer}_counts.tsv"; claim_temp "$pieces"; expected=0
    y1=$(openfema_edge "$url" "$where" "$count_by" asc "$dataset"); y1=${y1%%-*}
    y2=$(openfema_edge "$url" "$where" "$count_by" desc "$dataset"); y2=${y2%%-*}
    [[ "$y1" =~ ^[0-9]{4}$ && "$y2" =~ ^[0-9]{4}$ ]] || die "OpenFEMA gave no first/last ${count_by} for: ${where}"
    for ((y = y1; y <= y2; y++)); do
      c=$(openfema_count "$url" "(${where}) and ${count_by} ge ${y}-01-01T00:00:00.000Z and ${count_by} lt $((y + 1))-01-01T00:00:00.000Z" "$idf")
      [[ "$c" =~ ^[0-9]+$ ]] || die "OpenFEMA gave no count for ${count_by} in ${y} (got '${c}')"
      printf '%s\t%s\n' "$y" "$c" >> "$pieces"; expected=$((expected + c))
    done
    c=$(openfema_count "$url" "(${where}) and ${count_by} eq null" "$idf")
    [[ "$c" =~ ^[0-9]+$ ]] || die "OpenFEMA gave no count for ${count_by} null (got '${c}')"
    printf 'null\t%s\n' "$c" >> "$pieces"; expected=$((expected + c))
    [[ "$expected" -gt 0 ]] || die "OpenFEMA counts sum to 0 for: ${where}"
  fi
  echo "OpenFEMA reports ${expected} records for: ${where}${count_by:+ (counted in yearly pieces of ${count_by})}"

  claim_temp "$tmp"
  while :; do
    n=$((n + 1))
    page=$(printf '%s/%s_page_%04d.json' "$TMP_DIR" "$layer" "$n")
    claim_temp "$page"
    "${CURL[@]}" -G -o "$page" "$url" \
      --data-urlencode "\$filter=(${where}) and ${idf} gt ${last}" \
      --data-urlencode "\$orderby=${idf} asc" \
      --data-urlencode "\$top=${page_size}"
    jq -e --arg d "$dataset" 'has($d)' "$page" > /dev/null || { show_head "$page"; die "page ${n}: no ${dataset} records in the response"; }
    count=$(jq --arg d "$dataset" '.[$d] | length' "$page")
    if [[ "$count" -eq 0 ]]; then rm -f "$page"; break; fi
    newest=$(jq -r --arg d "$dataset" --arg f "$idf" '[.[$d][][$f]] | max' "$page")
    [[ "$newest" =~ ^[0-9]+$ && "$newest" -gt "$last" ]] || die "page ${n}: ${idf} did not advance past ${last} (got '${newest}')"
    pages+=("$page"); last="$newest"
    echo "Page ${n}: ${count} records, ${idf} up to ${last}"
    [[ "$count" -ge "$page_size" ]] || break    # a short page is the last one
    sleep "$pause"
  done
  [[ ${#pages[@]} -gt 0 ]] || die "OpenFEMA returned no records for: ${where}"

  # One read over every page, so the types are inferred from all rows. Dates
  # become TIMESTAMP; HUGEINT (DuckDB's guess for some integers, written to
  # Parquet as DOUBLE) is cast to BIGINT; JSON (DuckDB's type for a column that
  # is null in every row) is cast to VARCHAR. Nothing else changes.
  # Each page is first rewritten as one record per line (jq), so DuckDB streams
  # records instead of holding a whole 25 MB page as one value; reading the
  # policies pages as one object each ran out of memory.
  local lines=() ndj
  for page in "${pages[@]}"; do
    ndj="${page%.json}.ndjson"
    claim_temp "$ndj"
    jq -c --arg d "$dataset" '.[$d][]' "$page" > "$ndj"
    lines+=("$ndj")
  done
  list=$(printf "'%s'," "${lines[@]}"); list="[${list%,}]"
  local src="SELECT * FROM read_json(${list}, format = 'newline_delimited', sample_size = -1)"
  cols=$(duckdb -noheader -list -c "SELECT string_agg(CASE WHEN column_type = 'HUGEINT'
      THEN 'CAST(\"' || column_name || '\" AS BIGINT) AS \"' || column_name || '\"'
      WHEN column_type = 'JSON'
      THEN 'CAST(\"' || column_name || '\" AS VARCHAR) AS \"' || column_name || '\"'
      ELSE '\"' || column_name || '\"' END, ', ') FROM (DESCRIBE ${src});")
  duckdb -c "COPY (SELECT ${cols} FROM (${src}) ORDER BY ${idf}) TO '${tmp}' (FORMAT parquet, COMPRESSION zstd);"
  got=$(count_rows "$tmp")
  [[ "$got" == "$expected" ]] || die "landed $got rows but OpenFEMA reports $expected; bronze file left untouched"
  if [[ -n "$count_by" ]]; then
    # Every piece must match its own landed rows, so a short year is named
    bad=$(duckdb -noheader -list -c "
      WITH a AS (SELECT piece, n FROM read_csv('${pieces}', delim='\t', header=false, columns={'piece':'VARCHAR','n':'BIGINT'})),
           l AS (SELECT coalesce(CAST(year(\"${count_by}\") AS VARCHAR), 'null') AS piece, count(*) AS n FROM read_parquet('${tmp}') GROUP BY 1)
      SELECT coalesce(string_agg(coalesce(a.piece, l.piece) || ': API ' || coalesce(a.n, 0) || ', landed ' || coalesce(l.n, 0), '; '), '')
      FROM a FULL JOIN l ON a.piece = l.piece WHERE coalesce(a.n, 0) <> coalesce(l.n, 0);")
    [[ -z "$bad" ]] || die "pieces differ from the landed rows (${bad}); bronze file left untouched"
    echo "Completeness: $(wc -l < "$pieces" | tr -d ' ') pieces sum to ${expected}, equal to the landed rows, and every piece matches"
  fi
  again=$(openfema_refresh "$meta_url" "$dataset" "$version")
  [[ "$again" == "$refresh" ]] || die "FEMA refreshed ${dataset} during the download (${refresh} -> ${again}); bronze file left untouched. Run again."

  LOG_NOTE="source_refresh=${refresh}"
  finish_vector "$layer" "$cfg" "$tmp" "$out" "${pages[@]}" "${lines[@]}" ${pieces:+"$pieces"}
  printf '%s\n' "$refresh" > "$seen"     # recorded only after bronze was replaced
}

# 14: CONUS ZIP downloaded first (the .tif inside is deflated, so it
# can't be windowed remotely), windowed to the AOI as a COG, then the
# four-item run checklist from the config notes
land_mrlc() {
  local layer="$1" cfg="$2" year url member zip out tmp aoi_crs
  year=$(cfg_require "$cfg" filter year)
  url=$(cfg_require "$cfg" source url);         url="${url//\{year\}/$year}"
  member=$(cfg_require "$cfg" source member);   member="${member//\{year\}/$year}"
  out=$(bronze_path "$cfg");                    out="${out//\{year\}/$year}"
  tmp=$(tmp_path "$out")
  aoi_crs=$(cfg_require "$AOI_FILE" "" crs)
  require_aoi_bbox "$cfg"
  zip="${TMP_DIR}/$(basename "$url")"
  claim_temp "$tmp"
  echo "Year: $year   AOI: W=$WEST N=$NORTH E=$EAST S=$SOUTH ($aoi_crs)"
  download "$url" "$zip"
  gdal_translate -of COG -co RESAMPLING=NEAREST -co COMPRESS=DEFLATE \
    -projwin "$WEST" "$NORTH" "$EAST" "$SOUTH" -projwin_srs "$aoi_crs" \
    "/vsizip/${zip}/${member}" "$tmp"

  # Run checklist; PAM off so gdalinfo writes no .aux.xml
  local info covers nodata ct rat size native llx lly urx ury
  info=$(gdalinfo --config GDAL_PAM_ENABLED NO -json "$tmp") \
    || die "$tmp does not open with gdalinfo; bronze file and ZIP kept"
  # Coverage is tested in the raster's own CRS: the AOI boundary (1001 points
  # per edge), projected there, must lie inside the raster's bounds. gdalinfo's
  # wgs84Extent joins the raster's corners with straight lon/lat lines, which
  # cut inside a tilted raster, so it can't be used for this.
  native=$(cfg_require "$cfg" crs native)
  read -r llx lly urx ury < <(jq -r '.cornerCoordinates | "\(.lowerLeft[0]) \(.lowerLeft[1]) \(.upperRight[0]) \(.upperRight[1])"' <<<"$info")
  covers=$(duckdb -noheader -list -c "LOAD spatial;
    WITH edge(lon, lat) AS (
      SELECT ${WEST} + i * (${EAST} - ${WEST}) / 1000.0, ${SOUTH} FROM range(0, 1001) t(i)
      UNION ALL SELECT ${WEST} + i * (${EAST} - ${WEST}) / 1000.0, ${NORTH} FROM range(0, 1001) t(i)
      UNION ALL SELECT ${WEST}, ${SOUTH} + i * (${NORTH} - ${SOUTH}) / 1000.0 FROM range(0, 1001) t(i)
      UNION ALL SELECT ${EAST}, ${SOUTH} + i * (${NORTH} - ${SOUTH}) / 1000.0 FROM range(0, 1001) t(i)),
    p AS (SELECT ST_Transform(ST_Point(lon, lat), '${aoi_crs}', '${native}', always_xy := true) AS g FROM edge)
    SELECT min(ST_X(g)) >= ${llx} AND max(ST_X(g)) <= ${urx}
       AND min(ST_Y(g)) >= ${lly} AND max(ST_Y(g)) <= ${ury} FROM p;")
  nodata=$(jq -r '.bands[0].noDataValue // "none"' <<<"$info")
  ct=$(jq -r '.bands[0].colorTable.count // 0' <<<"$info")
  rat=$(jq -r '(.bands[0].rat // .rat // {row: []}).row | length' <<<"$info")
  size=$(jq -r '"\(.size[0])x\(.size[1])"' <<<"$info")
  if [[ ! -e "${tmp}.aux.xml" && "$rat" -eq 0 ]]; then rat=missing; fi
  echo "Checklist: covers AOI=$covers  nodata=$nodata  color table entries=$ct  RAT rows=$rat  size=$size px"
  [[ "$covers" == "true" ]] || die "extent does not cover the AOI; bronze file and ZIP kept"
  [[ "$nodata" == "250" ]]  || die "nodata is $nodata, expected 250; bronze file and ZIP kept"
  [[ "$ct" -gt 0 ]]         || die "no color table; bronze file and ZIP kept"
  [[ "$rat" != "missing" ]] || die "no class legend (RAT) embedded or in a sidecar; bronze file and ZIP kept"

  # A sidecar, if one was written, must travel with the .tif
  if [[ -e "${tmp}.aux.xml" ]]; then mv -f "${tmp}.aux.xml" "${out}.aux.xml"; fi
  replace_and_log "$layer" "$cfg" "$tmp" "$out" "pixels=${size}" "$zip"
}

# ---- Which method lands which layer ----
# The method for each layer is the one that ran on its first run (see
# each config's notes). Echoes "<function>|<description>".
method_for() {
  case "$1" in
    overture_buildings)    echo "land_duckdb_s3|duckdb read_parquet over S3, AOI bbox filter" ;;
    fema_nfhl)             echo "land_fema|curl one ZIP per county, ogr2ogr each .shp, DuckDB UNION ALL" ;;
    census_tracts)         echo "land_vsizip_where|ogr2ogr /vsizip//vsicurl/, -where" ;;
    usfs_wildfire)         echo "land_xlsx|curl xlsx to data/_tmp, duckdb read_xlsx" ;;
    tiger_counties)        echo "land_vsizip_where|ogr2ogr /vsizip//vsicurl/, -where" ;;
    usgs_gauge_locations)  echo "land_oapif|ogr2ogr OAPIF, -spat AOI, -where" ;;
    usgs_gauge_series_catalog) echo "land_oapif|ogr2ogr OAPIF, -spat AOI, -where, -nlt NONE" ;;
    usgs_gauge_daily)      echo "land_usgs_daily|curl GeoJSON per year, then last N days; DuckDB merge" ;;
    usace_nsi_structures)  echo "land_nsi|curl fmt=fs to data/_tmp, ogr2ogr GeoJSONSeq" ;;
    usgs_wbd_huc12)        echo "land_esrijson|ogr2ogr ESRIJSON query, AOI envelope" ;;
    mrlc_land_cover)       echo "land_mrlc|curl ZIP to data/_tmp, gdal_translate COG, checklist" ;;
    usa_structures)        echo "land_arcgis_paged|ArcGIS REST query, state where, paged by OBJECTID ranges" ;;
    census_cb_counties)    echo "land_vsizip_where|ogr2ogr /vsizip//vsicurl/, -where" ;;
    census_cb_cousub)      echo "land_vsizip_where|ogr2ogr /vsizip//vsicurl/, -where" ;;
    nfip_claims)           echo "land_openfema_paged|OpenFEMA API, paged by id, skipped when FEMA's refresh date is unchanged" ;;
    nfip_policies)         echo "land_openfema_paged|OpenFEMA API, paged by id, counted in yearly pieces, skipped when FEMA's refresh date is unchanged" ;;
    *)                    echo "" ;;
  esac
}

# Land one layer from its config
CURRENT_LAYER=""
run_layer() {
  local layer="$1" cfg method fn
  cfg=$(config_for "$layer")
  [[ -n "$cfg" ]] || die "No config in $CONFIG_DIR/ has name: $layer (try: $0 list)"
  if [[ "$(cfg_value "$cfg" "" tool)" == "python" ]]; then
    die "$layer ($cfg) is a Python raster pipeline. This script doesn't run it: it is left for week 9 (see the config notes), and its packages aren't installed in the environment yet."
  fi
  method=$(method_for "$layer")
  [[ -n "$method" ]] || die "$layer ($cfg) has no method in this script yet. Add one to method_for."
  fn="${method%%|*}"

  mkdir -p "$TMP_DIR" "$(dirname "$LOG_FILE")"
  echo "=== ${layer}  (${cfg}: ${method#*|}) ==="
  CURRENT_LAYER="$layer"
  TRACKED=()
  "$fn" "$layer" "$cfg"
}

# Say clearly which layer failed and that bronze was not touched; move
# its temp files to data/_tmp/failed/<now>/
on_exit() {
  local status=$? f stamp moved=0
  if [[ $status -ne 0 && -n "$CURRENT_LAYER" ]]; then
    stamp=$(date +%Y%m%d_%H%M%S)
    for f in ${TRACKED[@]+"${TRACKED[@]}"}; do
      if [[ -e "$f" ]]; then move_to_failed "$stamp" "$f"; moved=$((moved + 1)); fi
    done
    if [[ $moved -gt 0 ]]; then
      echo "FAILED: ${CURRENT_LAYER}. Its bronze file was not replaced; its temp files are in ${FAILED_DIR}/${stamp}/." >&2
    else
      echo "FAILED: ${CURRENT_LAYER}. Its bronze file was not replaced; it left no temp files." >&2
    fi
  fi
}
trap on_exit EXIT

# ---- Overture helpers (latest, themes, describe, preview) ----
# The release comes from config 01's URL, so it changes in one place.

# Bucket and release from a URL like s3://<bucket>/release/<release>/theme=...
url_bucket()  { local u="${1#s3://}"; echo "${u%%/*}"; }
url_release() { local u="${1#*/release/}"; echo "${u%%/*}"; }

# Release folders in the bucket, oldest first: by date, then by the
# patch number as a number (so .10 comes after .9)
overture_releases() {
  "${CURL[@]}" -sS "https://${1}.s3.${S3_REGION}.amazonaws.com/?list-type=2&prefix=release/&delimiter=/" \
    | grep -o '<Prefix>release/[^<]*/</Prefix>' \
    | sed 's#<Prefix>release/##; s#/</Prefix>##' \
    | sort -t. -k1,1 -k2,2n
}

# Fail clearly when the release pinned in a config is no longer on S3,
# instead of DuckDB's "No files found". URLs without /release/ pass.
require_release() {
  local url="$1" cfg="$2" bucket release releases newest
  [[ "$url" == s3://*/release/* ]] || return 0
  bucket=$(url_bucket "$url")
  release=$(url_release "$url")
  releases=$(overture_releases "$bucket") || die "Could not list releases in s3://${bucket}/release/"
  newest=$(tail -1 <<<"$releases")
  grep -qxF "$release" <<<"$releases" \
    || die "Overture release ${release} (pinned in ${cfg}) was removed from S3. Newest is ${newest}. Update source.url in the config; run \"$0 latest\" to see all releases."
}

overture_config() {
  local cfg
  cfg=$(config_for overture_buildings)
  [[ -n "$cfg" ]] || die "No config with name: overture_buildings"
  echo "$cfg"
}

overture_base() {
  local cfg url
  cfg=$(overture_config)
  url=$(cfg_require "$cfg" source url)
  require_release "$url" "$cfg"
  echo "${url%%/theme=*}"
}

# Turn "theme/type" into a full Overture path; leave full paths unchanged
resolve_source() {
  local src="$1" base
  if [[ "$src" == s3://* || "$src" == http*://* ]]; then
    echo "$src"
  elif [[ "$src" == */* ]]; then
    base=$(overture_base)
    echo "${base}/theme=${src%%/*}/type=${src#*/}/*"
  else
    die "Source must be theme/type (e.g. places/place) or a full path: $src"
  fi
}

# ---- Main ----
[[ $# -ge 1 ]] || usage
[[ -f "$AOI_FILE" ]] || die "AOI file not found: $AOI_FILE (run from the repo root)"

WEST=$(aoi_value west)
SOUTH=$(aoi_value south)
EAST=$(aoi_value east)
NORTH=$(aoi_value north)
for v in "$WEST" "$SOUTH" "$EAST" "$NORTH"; do
  [[ -n "$v" ]] || die "Could not read west/south/east/north from $AOI_FILE"
done

COMMAND="$1"

case "$COMMAND" in

  list)
    printf '%-24s %-38s %s\n' LAYER CONFIG METHOD
    for cfg in "$CONFIG_DIR"/[0-9]*.yaml; do
      name=$(cfg_value "$cfg" "" name)
      if [[ "$(cfg_value "$cfg" "" tool)" == "python" ]]; then
        desc="python, not run by this script (week 9)"
      else
        method=$(method_for "$name")
        desc="${method#*|}"
        [[ -n "$desc" ]] || desc="NO METHOD in this script"
      fi
      printf '%-24s %-38s %s\n' "$name" "$cfg" "$desc"
    done
    ;;

  all)
    for cfg in "$CONFIG_DIR"/[0-9]*.yaml; do
      name=$(cfg_value "$cfg" "" name)
      if [[ "$(cfg_value "$cfg" "" tool)" == "python" ]]; then
        echo "=== ${name}  (${cfg}): skipped, python pipeline left for week 9 ==="
        continue
      fi
      run_layer "$name"
    done
    echo "All layers landed. Log: $LOG_FILE"
    ;;

  latest)
    CFG=$(overture_config)
    URL=$(cfg_require "$CFG" source url)
    BUCKET=$(url_bucket "$URL")
    PINNED=$(url_release "$URL")
    RELEASES=$(overture_releases "$BUCKET") || die "Could not list releases in s3://${BUCKET}/release/"
    NEWEST=$(tail -1 <<<"$RELEASES")
    echo "Releases in s3://${BUCKET}/release/ (oldest first):"
    while read -r r; do
      mark=""
      if [[ "$r" == "$NEWEST" ]]; then mark="${mark}  <- newest"; fi
      if [[ "$r" == "$PINNED" ]]; then mark="${mark}  <- pinned"; fi
      echo "  ${r}${mark}"
    done <<<"$RELEASES"
    if grep -qxF "$PINNED" <<<"$RELEASES"; then
      echo "Pinned in ${CFG}: ${PINNED} (on S3)"
    else
      echo "Pinned in ${CFG}: ${PINNED} (MISSING: removed from S3; newest is ${NEWEST})"
    fi
    ;;

  themes)
    # Each Overture file sits at release/theme=.../type=.../file.parquet,
    # so three * levels reach the files; keep just the theme/type part.
    BASE=$(overture_base)
    duckdb -c "$SETUP
      SELECT DISTINCT regexp_extract(file, 'theme=[^/]+/type=[^/]+') AS theme_type
      FROM glob('${BASE}/*/*/*')
      ORDER BY theme_type;"
    ;;

  describe)
    [[ $# -eq 2 ]] || usage
    SOURCE=$(resolve_source "$2")
    duckdb -c "$SETUP
      DESCRIBE SELECT * FROM read_parquet('${SOURCE}');"
    ;;

  preview)
    [[ $# -eq 2 ]] || usage
    SOURCE=$(resolve_source "$2")
    duckdb -c "$SETUP
      SELECT * FROM read_parquet('${SOURCE}') LIMIT 5;"
    ;;

  -h|--help|help)
    usage
    ;;

  *)
    [[ $# -eq 1 ]] || usage
    run_layer "$COMMAND"
    ;;
esac
