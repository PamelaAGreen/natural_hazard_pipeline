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
--   flood_band_nsi the highest risk among the points: 'SFHA', then
--                  '0.2 PCT', then 'OUTSIDE'; NULL when unmatched
--   use_type       'Residential' if every point's base occtype (the part
--                  before the first '-') starts with RES; 'Non-residential'
--                  if none does; 'Mixed' otherwise
--   occ_codes      the distinct base occtypes, sorted and comma-separated
--                  (for example 'COM4, RES1')
--   main_occtype   the occtype of the point with the largest val_struct
--                  (ties: lowest fd_id)
--   Buildings with no NSI point: n_nsi 0, matched false, use_type,
--   occ_codes, main_occtype, flood_band_nsi and the sums are NULL.
--
-- FLOOD BAND FROM THE OUTLINE (design, verbatim): flood_band comes from the
--   building outline, not from its NSI points. FEMA's rule is that a
--   building is in the flood zone if any part of it touches the zone, with
--   no minimum overlap; water reaching one corner floods the building. So:
--     'SFHA'     the outline intersects any lake.silver_fema_nfhl polygon
--                with SFHA_TF = 'T';
--     '0.2 PCT'  else, it intersects a polygon with FLD_ZONE = 'X' and
--                ZONE_SUBTY '0.2 PCT ANNUAL CHANCE FLOOD HAZARD' or
--                'AREA WITH REDUCED FLOOD RISK DUE TO LEVEE';
--     'OUTSIDE'  otherwise.
--   Every building gets one, matched or not: a building with no NSI point
--   still has an outline band. Method: a bbox prefilter, an inner join that
--   keeps the highest-risk match per building, then a LEFT JOIN back by id.
--   The test runs in the stored CRS (a containment/touch test, not a
--   measurement).
--
-- WHY BOTH BANDS: flood_band_nsi is kept beside flood_band to show how point
--   data underrepresents the structures in each zone: an NSI point sits at
--   one spot inside the footprint, so a building that only touches a zone
--   is 'OUTSIDE' by its point. huc12_summary and huc12_occupancy still count
--   NSI points (by the point's flood_band in lake.structures_master), so
--   building-level totals and subbasin totals differ.
--
-- SENSITIVITY (measured at design time): shrinking each outline inward by 1 m
--   (negative buffer in EPSG:5070) still leaves 96.1% of SFHA buildings and
--   97.3% of 500-year buildings touching the zone, so about 4% of SFHA
--   buildings (3% of 500-year) depend on a marginal touch.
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
--   main_occtype, flood_band_nsi, flood_band, val_struct, val_cont,
--   pop2amu65, pop2amo65, pop2pmu65, pop2pmo65, geometry (Overture, as it is)
--
-- SURVIVORSHIP: Overture wins id, class, geometry and flood_band (the
--   table's subject is the building); FEMA supplies the polygons flood_band
--   tests against; NSI supplies every other column.
CREATE OR REPLACE TABLE lake.buildings AS
WITH aoi_counties AS (
  SELECT geometry
  FROM lake.silver_tiger_counties
  WHERE GEOID IN ('44001', '44003', '44005', '44007', '44009')
),
aoi_buildings AS (
  SELECT b.id, b.class, b.geometry, b.bbox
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
),
fema_bands AS (
  SELECT f.geometry, f.bbox,
         CASE WHEN f.SFHA_TF = 'T' THEN 1
              WHEN f.FLD_ZONE = 'X'
               AND f.ZONE_SUBTY IN ('0.2 PCT ANNUAL CHANCE FLOOD HAZARD',
                                    'AREA WITH REDUCED FLOOD RISK DUE TO LEVEE') THEN 2
         END AS band_rank
  FROM lake.silver_fema_nfhl f
),
outline_band AS (
  SELECT b.id, min(f.band_rank) AS band_rank
  FROM aoi_buildings b
  JOIN fema_bands f
    ON f.band_rank IS NOT NULL
   AND b.bbox.xmin <= f.bbox.xmax AND b.bbox.xmax >= f.bbox.xmin
   AND b.bbox.ymin <= f.bbox.ymax AND b.bbox.ymax >= f.bbox.ymin
   AND ST_Intersects(b.geometry, f.geometry)
  GROUP BY b.id
)
SELECT b.id,
       b.class,
       a.building_id IS NOT NULL AS matched,
       coalesce(a.n_nsi, 0) AS n_nsi,
       a.use_type,
       a.occ_codes,
       a.main_occtype,
       a.flood_band AS flood_band_nsi,
       CASE o.band_rank WHEN 1 THEN 'SFHA' WHEN 2 THEN '0.2 PCT' ELSE 'OUTSIDE' END AS flood_band,
       a.val_struct,
       a.val_cont,
       a.pop2amu65,
       a.pop2amo65,
       a.pop2pmu65,
       a.pop2pmo65,
       b.geometry
FROM aoi_buildings b
LEFT JOIN agg a ON a.building_id = b.id
LEFT JOIN outline_band o ON o.id = b.id;
