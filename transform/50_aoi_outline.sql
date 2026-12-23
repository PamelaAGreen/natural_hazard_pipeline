-- transform/50_aoi_outline.sql
-- WHAT: one row, the outline of the area of interest: the union of the AOI
--   county polygons from lake.silver_census_cb_counties.
--
-- GRAIN: one row (the whole AOI). Grain check: 1 row.
--
-- WHY THE CARTOGRAPHIC BOUNDARY COUNTIES (design, verbatim): the Census
--   cartographic boundary file (GENZ2025, 1:500,000) is clipped to the
--   shoreline, so the outline follows the coast. The TIGER/Line counties
--   (lake.silver_tiger_counties) include coastal water, so an outline made
--   from them ran out across open water, well past the shore. These counties
--   are generalized (simplified) for display, so this outline is for DRAWING
--   ONLY. Do not measure area or distance on it.
--
-- AOI COUNTIES (design, verbatim): county_fips is copied by hand from
--   configs/_aoi.yaml, as in transform 40 (buildings): 44001, 44003, 44005,
--   44007, 44009. The name below is copied by hand from the same file
--   (name: rhode_island). If the AOI changes, change both here by hand. The
--   county code in the Census table is GEOID.
--
-- COLUMNS: name (configs/_aoi.yaml name), geometry (the union of the county
--   polygons, as a MULTIPOLYGON, in the stored CRS; nothing is measured).
--
-- SURVIVORSHIP: lake.silver_census_cb_counties supplies the geometry (the
--   Census Bureau cartographic boundary counties); configs/_aoi.yaml
--   supplies the name.
--
-- USE: the AOI outline layer on the web map (configs/_web.yaml).
CREATE OR REPLACE TABLE lake.aoi_outline AS
SELECT 'rhode_island' AS name,
       ST_Multi(ST_CollectionExtract(ST_Union_Agg(geometry), 3)) AS geometry
FROM lake.silver_census_cb_counties
WHERE GEOID IN ('44001', '44003', '44005', '44007', '44009');
