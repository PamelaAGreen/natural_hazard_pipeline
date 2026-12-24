-- transform/60_tract_unit_weights.sql
-- WHAT: one row per census tract and reporting unit (grain key: tract_geoid,
--   unit_type, unit_id). The weight says what share of a tract belongs to
--   each unit. For a tract, the weights over its units sum to 1.
--
-- PURPOSE: apportion tract-level records (NFIP claims and policies arrive
--   with a block group, community and ZIP, no municipality) to reporting
--   units: multiply a tract's total by each weight and add up by unit.
--
-- REPORTING UNITS: county subdivisions from lake.silver_census_cb_cousub:
--   unit_type 'county_subdivision',
--   unit_id = GEOID, unit_name = NAMELSAD. The same layer works in every
--   state, so each unit carries a unit_kind from its LSAD:
--     government      43 town, 44 township, 25 city, 21 borough, 47 village,
--                     and the other general-purpose government codes
--                     37 municipality, 49 charter township, 39 plantation
--     statistical     22 census county division (CCD)
--     administrative  28 District
--     other           everything else (barrio, precinct, district (27),
--                     Township (45), unorganized territory, reservation ...)
--   Code 27 (district, VA and WV magisterial districts) and 45 (numbered
--   townships in AR, KS, MN, NC, NE) are in 'other' on purpose; move them
--   with one line in the CASE below if they belong elsewhere.
--   Places (cb_YYYY_us_place_500k) can be added later as a second unit_type
--   with the same columns. They do not cover the whole state, so they will
--   need an "outside any place" remainder.
--
-- WHY STRUCTURES, NOT LAND AREA (design, verbatim): people and buildings are
--   not spread evenly over a tract's land, so splitting a tract by area would
--   put insured buildings in the wrong unit. Weights are the share of the
--   tract's structures instead. Land area is only the fallback for a tract
--   that has none.
--
-- WEIGHTS (design, verbatim):
--   method 'structures': each NSI structure in lake.structures_master with
--     in_aoi and NOT is_phantom is counted in the unit its point falls in.
--     Its tract is the first 11 digits of its cbfips (lake.silver_usace_nsi_structures,
--     joined on fd_id); its county is the first 5. weight = the unit's
--     share of the tract's structures. Units with no structures in the
--     tract get no row.
--   Points that fall in no unit (the boundaries are shoreline-clipped and
--     generalized): assigned to the nearest unit in the same county,
--     measured in EPSG:5070 (measure_crs, configs/_aoi.yaml), never in the
--     stored 4326. They count in n_struct like any other point. Ties (equal
--     distance, or a point on an edge shared by two units) go to the lowest
--     unit_id, so the result is the same every run.
--   method 'area': a tract in lake.silver_census_tracts with no structures
--     is split by each unit's share of the tract's land area: the overlap
--     of tract and unit measured in EPSG:5070, over the sum of the tract's
--     overlaps with units of its own county (the tract polygon includes
--     water; the unit boundaries do not, so the tract's own area is not
--     the denominator). n_struct is 0. A tract with no overlap with any
--     unit (open water) has no row.
--
-- COLUMNS:
--   tract_geoid  11-digit census tract
--   county_fips  its county, the first 5 digits of tract_geoid
--   unit_type    'county_subdivision'
--   unit_id      the unit's GEOID
--   unit_name    the unit's NAMELSAD (for example 'Warwick city')
--   unit_kind    government | statistical | administrative | other (see above)
--   n_struct     structures counted in this tract and unit (0 for 'area')
--   weight       share of the tract in this unit, in (0, 1]
--   method       'structures' or 'area'
--
-- MEASURED (2026-12-24, Rhode Island): 295 rows, 249 tracts, 39 units (all
--   'government': 31 towns, 8 cities). Weights sum to 1 for every tract.
--   360,549 points (all in_aoi, non-phantom NSI points), every one counted:
--   360,345 fall in a unit and 204 (0.06%, in 30 tracts) went to the nearest
--   unit in their county, 0.1 to 293.5 m away (median 11.5 m, 5 over 100 m).
--   247 tracts use 'structures' (291 rows): 207 lie wholly in one unit, 40
--   are split, and the largest second share is 0.78% (tract 44007012802,
--   North Smithfield 99.22% and Woonsocket 0.78%; by land area the same
--   tract would be split more). 2 tracts use 'area' (4 rows): 44005990000
--   (Newport 91.4%, Tiverton 8.6%) and 44009990100 (North Kingstown 91.6%,
--   Narragansett 8.4%), both water-only tracts with no structures. Tract
--   44009990200 (open water, no land) overlaps no unit and has no rows.
--
-- Nothing here is typed per state: the units and counties come from the lake
-- tables, which the AOI (configs/_aoi.yaml) already filtered.
CREATE OR REPLACE TABLE lake.tract_unit_weights AS
WITH
units AS (
  SELECT GEOID AS unit_id,
         NAMELSAD AS unit_name,
         STATEFP || COUNTYFP AS county_fips,
         CASE
           WHEN LSAD IN ('43', '44', '25', '21', '47', '37', '49', '39') THEN 'government'
           WHEN LSAD = '22' THEN 'statistical'
           WHEN LSAD = '28' THEN 'administrative'
           ELSE 'other'
         END AS unit_kind,
         geometry AS geom,
         ST_Transform(geometry, 'EPSG:4326', 'EPSG:5070', always_xy := true) AS geom_m
  FROM lake.silver_census_cb_cousub
),
pts AS (
  SELECT s.fd_id,
         left(n.cbfips, 11) AS tract_geoid,
         left(n.cbfips, 5) AS county_fips,
         s.geometry AS geom
  FROM lake.structures_master s
  JOIN lake.silver_usace_nsi_structures n USING (fd_id)
  WHERE s.in_aoi AND NOT s.is_phantom
),
-- the unit each point falls in (a point on a shared edge: lowest unit_id)
inside AS (
  SELECT p.fd_id, u.unit_id
  FROM pts p
  JOIN units u ON ST_Intersects(u.geom, p.geom)
  QUALIFY row_number() OVER (PARTITION BY p.fd_id ORDER BY u.unit_id) = 1
),
-- points in no unit: the nearest unit in the same county, distance in EPSG:5070
nearest AS (
  SELECT m.fd_id, u.unit_id
  FROM (SELECT p.* FROM pts p ANTI JOIN inside i USING (fd_id)) m
  JOIN units u ON u.county_fips = m.county_fips
  QUALIFY row_number() OVER (
            PARTITION BY m.fd_id
            ORDER BY ST_Distance(ST_Transform(m.geom, 'EPSG:4326', 'EPSG:5070', always_xy := true), u.geom_m),
                     u.unit_id) = 1
),
assigned AS (
  SELECT fd_id, unit_id FROM inside
  UNION ALL
  SELECT fd_id, unit_id FROM nearest
),
by_structures AS (
  SELECT p.tract_geoid,
         u.unit_id,
         count(*) AS n_struct
  FROM pts p
  JOIN assigned a USING (fd_id)
  JOIN units u USING (unit_id)
  GROUP BY p.tract_geoid, u.unit_id
),
-- tracts with no structures: share of land area, overlap measured in EPSG:5070
by_area AS (
  SELECT t.GEOID AS tract_geoid,
         u.unit_id,
         ST_Area(ST_Intersection(
           ST_Transform(t.geometry, 'EPSG:4326', 'EPSG:5070', always_xy := true), u.geom_m)) AS overlap_m2
  FROM lake.silver_census_tracts t
  JOIN units u ON u.county_fips = left(t.GEOID, 5)
              AND ST_Intersects(
                    ST_Transform(t.geometry, 'EPSG:4326', 'EPSG:5070', always_xy := true), u.geom_m)
  WHERE t.GEOID NOT IN (SELECT tract_geoid FROM by_structures)
),
weights AS (
  SELECT tract_geoid, unit_id, n_struct,
         n_struct / sum(n_struct) OVER (PARTITION BY tract_geoid) AS weight,
         'structures' AS method
  FROM by_structures
  UNION ALL
  SELECT tract_geoid, unit_id, 0 AS n_struct,
         overlap_m2 / sum(overlap_m2) OVER (PARTITION BY tract_geoid) AS weight,
         'area' AS method
  FROM by_area
  WHERE overlap_m2 > 0
)
SELECT w.tract_geoid,
       left(w.tract_geoid, 5) AS county_fips,
       'county_subdivision' AS unit_type,
       w.unit_id,
       u.unit_name,
       u.unit_kind,
       w.n_struct,
       w.weight,
       w.method
FROM weights w
JOIN units u USING (unit_id)
ORDER BY w.tract_geoid, unit_type, w.unit_id;
