-- transform/59_reporting_units.sql
-- WHAT: the reporting units, one row per unit (grain key: unit_type, unit_id).
--   The single home of the unit list and of the unit_kind mapping, so the
--   transforms that apportion or total by unit (60 and 61) read it and never
--   keep a copy of the mapping.
--
-- UNITS: county subdivisions from lake.silver_census_cb_cousub:
--   unit_type 'county_subdivision', unit_id = GEOID, unit_name = NAMELSAD,
--   county_fips = STATEFP || COUNTYFP (a county subdivision lies in one
--   county). The same layer works in every state, so each unit carries a
--   unit_kind from its LSAD:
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
--
-- PLACES LATER: places (cb_YYYY_us_place_500k, incorporated cities) can be
--   added as a second unit_type with the same columns (UNION ALL below).
--   They do not cover the whole state, so they will need an "outside any
--   place" remainder, and a county_fips for each place.
--
-- COLUMNS:
--   unit_type    'county_subdivision'
--   unit_id      the unit's GEOID
--   unit_name    the unit's NAMELSAD (for example 'Warwick city')
--   unit_kind    government | statistical | administrative | other
--   county_fips  the unit's county, 5 digits
--   geometry     the cartographic boundary polygon, in the stored CRS (4326);
--                generalized and shoreline-clipped, so for assigning points,
--                not for measuring
CREATE OR REPLACE TABLE lake.reporting_units AS
SELECT 'county_subdivision' AS unit_type,
       GEOID AS unit_id,
       NAMELSAD AS unit_name,
       CASE
         WHEN LSAD IN ('43', '44', '25', '21', '47', '37', '49', '39') THEN 'government'
         WHEN LSAD = '22' THEN 'statistical'
         WHEN LSAD = '28' THEN 'administrative'
         ELSE 'other'
       END AS unit_kind,
       STATEFP || COUNTYFP AS county_fips,
       geometry
FROM lake.silver_census_cb_cousub
ORDER BY unit_type, unit_id;
