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
-- AOI COUNTIES (design, verbatim): lake.silver_census_cb_counties holds only
--   the AOI counties: config 17 filters the national file by the county_fips
--   in configs/_aoi.yaml when it is ingested. So the outline is the union of
--   every row of the table, and no county codes are typed here. This works
--   for any AOI (a whole state, or a few counties); Rhode Island is the worked
--   example, with 44001, 44003, 44005, 44007 and 44009. The table is rebuilt
--   by hand (config 17 is not in the nightly run), so after an AOI change,
--   re-ingest it before this transform runs.
--   The name below is still copied by hand from the same file
--   (name: rhode_island): SQL cannot read the YAML.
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
FROM lake.silver_census_cb_counties;
