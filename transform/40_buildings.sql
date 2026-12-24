-- transform/40_buildings.sql
-- WHAT: one row per USA Structures building in the AOI counties (grain key:
--   build_id, the USA Structures BUILD_ID), with the NSI attributes of the
--   points linked to it combined into one row. Buildings with no NSI point
--   are kept (matched = false).
--
-- WHY USA STRUCTURES, NOT OVERTURE (measured 2026-12-23): Overture missed
--   up to 72% of the buildings NSI points sit on in some tracts (tract
--   44007015000: 72.2%; 11 tracts are over 25%; 8,782 of 360,549 in_aoi,
--   non-phantom points overall, 2.4%). USA Structures (FEMA / Oak Ridge
--   National Laboratory, lake.silver_usa_structures) has a building within
--   20 m of 357,045 of those 360,549 points (99.0%), and in the 11 worst
--   tracts only 125 of 12,214 points (1.0%) have none.
--
-- AOI COUNTIES (design, verbatim): a building is in the table when its FIPS
--   (the USA Structures county code) is one of the AOI counties, read from
--   lake.silver_tiger_counties. Config 06 fills that table with exactly the
--   county_fips in configs/_aoi.yaml and the nightly run refreshes it, so
--   nothing is typed here and the table follows the AOI; the county code in
--   it is GEOID. This works for any AOI (a whole state, or a few counties).
--   Rhode Island is the worked example: its five counties are 44001, 44003,
--   44005, 44007 and 44009. Checked (2026-12-23, 2026-12-24): this gives the
--   same 397,288 buildings as intersecting the county polygons in
--   lake.silver_tiger_counties, and the same as the typed list it replaced.
--   One FIPS per building, so a building is never two rows.
--
-- NSI LINK BY LOCATION (design, verbatim): from lake.structures_master, only
--   in_aoi and NOT is_phantom points. Each point goes to the building it
--   falls inside; if it falls inside none, to the nearest building within
--   20 m (the same near_m as transform 10). Distances are measured in
--   EPSG:5070 (measure_crs, configs/_aoi.yaml), never in the stored 4326.
--   Ties (equal distance, or a point inside overlapping buildings) go to the
--   lowest BUILD_ID, so the result is the same every run. A point with no
--   building within 20 m is not linked: it stays on the NSI points layer
--   (3,504 at design time). One building can get several points; a point
--   goes to exactly one building.
--
-- WHY LOCATION AND NOT usastrucid: NSI's usastrucid is empty for 44% of the
--   points and matches a BUILD_ID for only 46,507 of 360,549 (12.9%; it
--   never matches a UUID). But where it does match, it agrees with the
--   location link 99.97% of the time (46,485 of the 46,499 that also have a
--   location link), and the matched building contains the point for 46,307
--   of the 46,507. So the ID is right when present, and that supports the
--   location link, which covers 99.0% of points.
--
-- NO OUTBUILDING FILTER: OUTBLDG is empty in all 397,288 buildings, so there
--   is nothing to filter on (transform 10 filters Overture's class, which
--   USA Structures does not have). Sheds and garages are in the table. At
--   design time 63,722 buildings (16.0%) had no NSI point, 83% of them
--   Residential.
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
--   keeps the highest-risk match per building, then a LEFT JOIN back by
--   build_id. The test runs in the stored CRS (a containment/touch test, not
--   a measurement).
--
-- WHY BOTH BANDS: flood_band_nsi is kept beside flood_band to show how point
--   data underrepresents the structures in each zone: an NSI point sits at
--   one spot inside the footprint, so a building that only touches a zone
--   is 'OUTSIDE' by its point. Among matched buildings at design time, 15,119
--   touch the SFHA by outline but only 12,155 are SFHA by their points
--   (19.6% missed; $12.5 billion of val_struct by outline, $7.3 billion by
--   points). huc12_summary and huc12_occupancy still count NSI points (by
--   the point's flood_band in lake.structures_master), so building-level
--   totals and subbasin totals differ.
--
-- SENSITIVITY (measured 2026-12-23): shrinking each outline inward by 1 m
--   (negative buffer in EPSG:5070) still leaves 96.5% of SFHA buildings
--   (18,288 of 18,951) touching the zone, and 98.0% of 500-year buildings
--   (33,679 of 34,369; the 500-year is SFHA plus 0.2 PCT, every building in
--   either zone) touching one of the two. So about 3.5% of SFHA buildings
--   (2.0% of 500-year) depend on a marginal touch.
--
-- VINTAGE (measured 2026-12-23, lake.silver_usa_structures): the USA
--   Structures footprints come from imagery dated 2011-08-30 to 2025-10-25.
--   By IMAGE_DATE year: 2025 79.2% (314,695), 2011 12.1% (48,193; these are
--   the SOURCE = NGA ones), 2019 5.8% (23,103), 2018 1.1%, 2024 0.7%,
--   2016 0.5%, 2022 0.3%, 2021 0.2%, 2023 and 2014 under 0.05%, 76 null.
--   By PROD_DATE year: 2026 80.4% (latest 2026-03), 2020 7.5%, 2011 12.1%.
--   NSI points are the 2026 release. So most footprints are about a year
--   older than the NSI points, and the 12.1% from 2011 imagery are the
--   likeliest to lack a newer building, which would leave its NSI point
--   unlinked.
--
-- WHY THESE RULES:
--   flood_band is the highest risk because a planner needs to know if any
--   part of a building is in the 100-year zone. use_type and occ_codes
--   exist because 74% of buildings with 2 or more NSI points (12,859 of
--   17,404 at design time) have more than one occupancy code, mostly mixed
--   use: NSI splits a shared footprint into one point per occupancy, so no
--   single occtype describes the building. main_occtype is kept as the
--   single-code summary.
--
-- NOT IN THIS TABLE: NSI points with no building within 20 m (3,504 at
--   design time: in_aoi, not phantom) stay on the NSI points layer. Phantom
--   points (is_phantom, decided in transform 10 against Overture) are not
--   linked either; 287 of the 1,268 in_aoi phantoms do have a USA
--   Structures building within 20 m, which transform 10 may want to
--   reconsider.
--
-- COLUMNS:
--   build_id, occ_cls (USA Structures OCC_CLS), matched, n_nsi, use_type,
--   occ_codes, main_occtype, flood_band_nsi, flood_band, val_struct,
--   val_cont, pop2amu65, pop2amo65, pop2pmu65, pop2pmo65, geometry (USA
--   Structures, as it is)
--
-- SURVIVORSHIP: USA Structures wins build_id, occ_cls, geometry and
--   flood_band (the table's subject is the building); FEMA supplies the
--   polygons flood_band tests against; NSI supplies every other column.
CREATE OR REPLACE TABLE lake.buildings AS
WITH aoi_buildings AS (
  SELECT BUILD_ID AS build_id, OCC_CLS AS occ_cls, geometry, bbox,
         ST_Transform(geometry, 'EPSG:4326', 'EPSG:5070', always_xy := true) AS g
  FROM lake.silver_usa_structures
  WHERE FIPS IN (SELECT GEOID FROM lake.silver_tiger_counties)
),
nsi AS (
  SELECT fd_id, occtype, split_part(occtype, '-', 1) AS base,
         val_struct, val_cont, pop2amu65, pop2amo65, pop2pmu65, pop2pmo65,
         CASE flood_band WHEN 'SFHA' THEN 1 WHEN '0.2 PCT' THEN 2 ELSE 3 END AS band_rank,
         ST_Transform(geometry, 'EPSG:4326', 'EPSG:5070', always_xy := true) AS g
  FROM lake.structures_master
  WHERE in_aoi AND NOT is_phantom
),
link AS (
  SELECT fd_id, build_id
  FROM (SELECT n.fd_id, b.build_id, ST_Distance(n.g, b.g) AS d
        FROM nsi n
        JOIN aoi_buildings b ON ST_DWithin(n.g, b.g, 20.0)
       )
  QUALIFY row_number() OVER (PARTITION BY fd_id ORDER BY d, build_id) = 1
),
pts AS (
  SELECT l.build_id, n.fd_id, n.occtype, n.base,
         n.val_struct, n.val_cont, n.pop2amu65, n.pop2amo65, n.pop2pmu65, n.pop2pmo65,
         n.band_rank,
         row_number() OVER (PARTITION BY l.build_id
                            ORDER BY n.val_struct DESC NULLS LAST, n.fd_id) AS value_rank
  FROM nsi n
  JOIN link l USING (fd_id)
),
agg AS (
  SELECT build_id,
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
  GROUP BY build_id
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
  SELECT b.build_id, min(f.band_rank) AS band_rank
  FROM aoi_buildings b
  JOIN fema_bands f
    ON f.band_rank IS NOT NULL
   AND b.bbox.xmin <= f.bbox.xmax AND b.bbox.xmax >= f.bbox.xmin
   AND b.bbox.ymin <= f.bbox.ymax AND b.bbox.ymax >= f.bbox.ymin
   AND ST_Intersects(b.geometry, f.geometry)
  GROUP BY b.build_id
)
SELECT b.build_id,
       b.occ_cls,
       a.build_id IS NOT NULL AS matched,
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
LEFT JOIN agg a ON a.build_id = b.build_id
LEFT JOIN outline_band o ON o.build_id = b.build_id;
