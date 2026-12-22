-- transform/40_buildings.sql
-- WHAT: one row per Overture building in the AOI counties (grain key: id,
--   the Overture id), with the NSI attributes of the points inside it
--   combined into one row. A building that touches two counties is one row.
--   Buildings with no NSI point are kept (matched = false).
--
-- AOI COUNTIES (design, verbatim): the county polygons in
--   lake.silver_tiger_counties whose GEOID is one of the county_fips in
--   configs/_aoi.yaml. The five FIPS codes below are copied by hand from
--   that file (44001, 44003, 44005, 44007, 44009), as in_aoi is in
--   transform 10. A building is in the table when it intersects any of
--   those polygons. EXISTS is used, not a join, so a building that touches
--   two counties is one row.
--
-- NSI POINTS (design, verbatim): from lake.structures_master, only in_aoi
--   and NOT is_phantom points, joined by building_id (the Overture id each
--   point was matched to in transform 10).
--
-- COMBINING RULES for a building with several points:
--   n_nsi          number of points
--   val_struct, val_cont, pop2amu65, pop2amo65, pop2pmu65, pop2pmo65
--                  sums over the points
--   flood_band     the highest risk among the points: 'SFHA', then
--                  '0.2 PCT', then 'OUTSIDE'
--   use_type       'Residential' if every point's base occtype (the part
--                  before the first '-') starts with RES; 'Non-residential'
--                  if none does; 'Mixed' otherwise
--   occ_codes      the distinct base occtypes, sorted and comma-separated
--                  (for example 'COM4, RES1')
--   main_occtype   the occtype of the point with the largest val_struct
--                  (ties: lowest fd_id)
--   Buildings with no NSI point: n_nsi 0, matched false, use_type,
--   occ_codes, main_occtype, flood_band and the sums are NULL.
--
-- WHY THESE RULES:
--   flood_band is the highest risk because a planner needs to know if any
--   part of a building is in the 100-year zone. use_type and occ_codes
--   exist because 75% of buildings with 2 or more NSI points (12,302 of
--   16,284 at design time) mix occupancy types, mostly mixed use: NSI
--   splits a shared footprint into one point per occupancy, so no single
--   occtype describes the building. main_occtype is kept as the
--   single-code summary.
--
-- NOT IN THIS TABLE: NSI points with no building (11,109 at design time:
--   in_aoi, not phantom, building_id NULL) stay on the NSI points layer.
--
-- COLUMNS:
--   id, class (Overture), matched, n_nsi, use_type, occ_codes,
--   main_occtype, flood_band, val_struct, val_cont, pop2amu65, pop2amo65,
--   pop2pmu65, pop2pmo65, geometry (Overture, as it is)
--
-- SURVIVORSHIP: Overture wins id, class and geometry (the table's subject
--   is the building); NSI supplies every other column.
CREATE OR REPLACE TABLE lake.buildings AS
WITH aoi_counties AS (
  SELECT geometry
  FROM lake.silver_tiger_counties
  WHERE GEOID IN ('44001', '44003', '44005', '44007', '44009')
),
aoi_buildings AS (
  SELECT b.id, b.class, b.geometry
  FROM lake.silver_overture_buildings b
  WHERE EXISTS (SELECT 1 FROM aoi_counties c WHERE ST_Intersects(b.geometry, c.geometry))
),
pts AS (
  SELECT building_id, fd_id, occtype, split_part(occtype, '-', 1) AS base,
         val_struct, val_cont, pop2amu65, pop2amo65, pop2pmu65, pop2pmo65,
         CASE flood_band WHEN 'SFHA' THEN 1 WHEN '0.2 PCT' THEN 2 ELSE 3 END AS band_rank,
         row_number() OVER (PARTITION BY building_id
                            ORDER BY val_struct DESC NULLS LAST, fd_id) AS value_rank
  FROM lake.structures_master
  WHERE in_aoi AND NOT is_phantom AND building_id IS NOT NULL
),
agg AS (
  SELECT building_id,
         count(*) AS n_nsi,
         CASE WHEN bool_and(base LIKE 'RES%') THEN 'Residential'
              WHEN NOT bool_or(base LIKE 'RES%') THEN 'Non-residential'
              ELSE 'Mixed' END AS use_type,
         string_agg(DISTINCT base, ', ' ORDER BY base) AS occ_codes,
         max(occtype) FILTER (WHERE value_rank = 1) AS main_occtype,
         CASE min(band_rank) WHEN 1 THEN 'SFHA' WHEN 2 THEN '0.2 PCT' ELSE 'OUTSIDE' END AS flood_band,
         sum(val_struct) AS val_struct,
         sum(val_cont) AS val_cont,
         sum(pop2amu65)::BIGINT AS pop2amu65,
         sum(pop2amo65)::BIGINT AS pop2amo65,
         sum(pop2pmu65)::BIGINT AS pop2pmu65,
         sum(pop2pmo65)::BIGINT AS pop2pmo65
  FROM pts
  GROUP BY building_id
)
SELECT b.id,
       b.class,
       a.building_id IS NOT NULL AS matched,
       coalesce(a.n_nsi, 0) AS n_nsi,
       a.use_type,
       a.occ_codes,
       a.main_occtype,
       a.flood_band,
       a.val_struct,
       a.val_cont,
       a.pop2amu65,
       a.pop2amo65,
       a.pop2pmu65,
       a.pop2pmo65,
       b.geometry
FROM aoi_buildings b
LEFT JOIN agg a ON a.building_id = b.id;
