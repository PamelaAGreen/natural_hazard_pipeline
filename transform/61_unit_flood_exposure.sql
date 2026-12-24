-- transform/61_unit_flood_exposure.sql
-- WHAT: one row per reporting unit and flood band (grain key: unit_type,
--   unit_id, flood_band). Every unit has a row for every band, with zeros
--   where there is nothing.
--
-- PURPOSE: flood exposure by municipality: how many buildings, how much
--   structure value and how many people sit in each flood band, for each
--   reporting unit, and each measure's share of the unit's total.
--
-- UNITS: lake.reporting_units (transform 59), the same units and the same
--   unit_kind as transform 60, so the mapping lives in one place. This
--   transform uses unit_type 'county_subdivision'. Places can be added there
--   later as a second unit_type; this transform then needs no change except
--   how a building is assigned to a place and the "outside any place"
--   remainder.
--
-- BUILDINGS (design, verbatim): from lake.buildings. Each building goes to
--   the unit containing a point on its surface (ST_PointOnSurface of the
--   outline), or, if the point falls in none (the unit boundaries are
--   shoreline-clipped and generalized), to the nearest unit in the same
--   county, distance measured in EPSG:5070 (measure_crs, configs/_aoi.yaml),
--   never in the stored 4326. The county is the building's FIPS in
--   lake.silver_usa_structures (joined on BUILD_ID). A point on an edge
--   shared by two units, or equally near two units, goes to the lowest
--   unit_id, so the result is the same every run. A building is counted in
--   exactly one unit and one band.
--
-- FLOOD BAND: the building's outline band, lake.buildings.flood_band, with
--   its values exactly as they are there: 'SFHA', '0.2 PCT', 'OUTSIDE'. It
--   follows FEMA's any-part rule: a building is in a flood zone if any part
--   of its outline touches the zone, with no minimum overlap (see transform
--   40). The 500-YEAR TOTAL is the 100-year band plus the additional
--   500-year band: 'SFHA' + '0.2 PCT'. '0.2 PCT' alone is the additional
--   500-year band (it excludes the SFHA); it is not the 500-year total.
--   The three bands are listed here and any other band found in
--   lake.buildings is added, so no building is ever left out.
--
-- MEASURES per unit and band:
--   buildings          buildings (all, matched or not)
--   res_buildings      buildings whose use_type is 'Residential' or 'Mixed'
--   matched_buildings  buildings matched to at least one NSI point
--   val_struct         NSI structure value, dollars (sum over matched buildings)
--   pop_night_u65      people at night, under 65 (pop2amu65), and
--   pop_night_o65      people at night, 65 and over (pop2amo65): NSI's
--                      night-time (2 a.m.) population estimates for each
--                      structure, summed. They are estimates for the
--                      structure, not a count of residents, and the
--                      daytime counts (pop2pm...) are not used.
--   <measure>_share    each of the six measures above as a share of the
--                      unit's total across all bands (so a unit's shares
--                      sum to 1 over its bands); NULL when the unit's total
--                      is 0, because a share of nothing is undefined
--
-- FOR COMPARISON (NSI points):
--   n_nsi_points   the count of NSI points in the unit and band, each point
--                  in the band of its own location (lake.structures_master
--                  flood_band, in_aoi and NOT is_phantom). A point goes to
--                  the unit it falls in, or the nearest unit in its county
--                  (the first 5 digits of its cbfips in
--                  lake.silver_usace_nsi_structures), the same rule as for
--                  buildings. This counts every point, including those
--                  with no building within 20 m (transform 40).
--   n_nsi_linked   the NSI points linked to the buildings in the unit and
--                  band (sum of n_nsi), so each point is in the band of
--                  its BUILDING's outline. Added so the two bands can be
--                  compared in the same unit: n_nsi_linked minus
--                  n_nsi_points shows how many points the outline rule
--                  moves into or out of a band (and, over all bands, the
--                  points not linked to a building).
--
-- MEASURED (2026-12-24, Rhode Island): 117 rows = 39 units x 3 bands, one per
--   key. The table's totals equal lake.buildings': 397,288 buildings (each
--   counted once), 306,226 residential or mixed, 333,566 matched, structure
--   value $170,989,953,804, 920,283 people at night under 65 and 200,986 at
--   65 and over, and 357,045 linked NSI points; n_nsi_points totals 360,549
--   (every in_aoi, non-phantom point; the 3,504 not linked to a building are
--   the difference). 396,938 buildings have a surface point inside a unit and
--   350 (0.09%) went to the nearest unit in their county, 0 to 815.9 m away
--   (median 12.9 m, 22 over 100 m). 204 NSI points (0.06%) did the same.
--   500-year total (SFHA + 0.2 PCT) by building: 4,816 in Warwick city
--   (13.9% of its buildings) is the most; Barrington town has the highest
--   share, 54.0% (3,932 of 7,282). Outline band against point band: over all
--   units the NSI points by their buildings' outline are 17,260 in the SFHA
--   against 13,850 by their own location (+24.6%), and 31,407 against
--   27,709 in the 500-year total (+13.3%); the outline count is higher in the
--   SFHA in all 39 units (+9.3% to +360%, the large percentages where a unit
--   has few points).
--
-- COLUMNS: unit_type, unit_id, unit_name, unit_kind, county_fips,
--   flood_band, buildings, res_buildings, matched_buildings, val_struct,
--   pop_night_u65, pop_night_o65, n_nsi_linked, n_nsi_points, then the six
--   <measure>_share columns (buildings_share, res_buildings_share,
--   matched_buildings_share, val_struct_share, pop_night_u65_share,
--   pop_night_o65_share).
CREATE OR REPLACE TABLE lake.unit_flood_exposure AS
WITH
units AS (
  SELECT unit_type, unit_id, unit_name, unit_kind, county_fips,
         geometry AS geom,
         ST_Transform(geometry, 'EPSG:4326', 'EPSG:5070', always_xy := true) AS geom_m
  FROM lake.reporting_units
  WHERE unit_type = 'county_subdivision'
),
bands AS (
  SELECT flood_band FROM (VALUES ('SFHA'), ('0.2 PCT'), ('OUTSIDE')) AS v(flood_band)
  UNION
  SELECT DISTINCT flood_band FROM lake.buildings WHERE flood_band IS NOT NULL
),
-- buildings: a point on the surface of each outline, and its county
bpts AS (
  SELECT b.build_id, s.county_fips, b.flood_band, b.use_type, b.matched,
         b.val_struct, b.pop2amu65, b.pop2amo65, b.n_nsi,
         ST_PointOnSurface(b.geometry) AS pt
  FROM lake.buildings b
  JOIN (SELECT BUILD_ID AS build_id, FIPS AS county_fips FROM lake.silver_usa_structures) s USING (build_id)
),
b_inside AS (
  SELECT p.build_id, u.unit_id
  FROM bpts p
  JOIN units u ON ST_Intersects(u.geom, p.pt)
  QUALIFY row_number() OVER (PARTITION BY p.build_id ORDER BY u.unit_id) = 1
),
b_nearest AS (
  SELECT m.build_id, u.unit_id
  FROM (SELECT p.* FROM bpts p ANTI JOIN b_inside i USING (build_id)) m
  JOIN units u ON u.county_fips = m.county_fips
  QUALIFY row_number() OVER (
            PARTITION BY m.build_id
            ORDER BY ST_Distance(ST_Transform(m.pt, 'EPSG:4326', 'EPSG:5070', always_xy := true), u.geom_m),
                     u.unit_id) = 1
),
b_assigned AS (
  SELECT build_id, unit_id FROM b_inside
  UNION ALL
  SELECT build_id, unit_id FROM b_nearest
),
b_agg AS (
  SELECT a.unit_id, p.flood_band,
         count(*) AS buildings,
         count(*) FILTER (WHERE p.use_type IN ('Residential', 'Mixed')) AS res_buildings,
         count(*) FILTER (WHERE p.matched) AS matched_buildings,
         coalesce(sum(p.val_struct ORDER BY p.build_id), 0) AS val_struct,   -- ordered: a float sum in a fixed order is the same every run
         CAST(coalesce(sum(p.pop2amu65), 0) AS BIGINT) AS pop_night_u65,
         CAST(coalesce(sum(p.pop2amo65), 0) AS BIGINT) AS pop_night_o65,
         CAST(coalesce(sum(p.n_nsi), 0) AS BIGINT) AS n_nsi_linked
  FROM bpts p
  JOIN b_assigned a USING (build_id)
  GROUP BY a.unit_id, p.flood_band
),
-- NSI points, each in the band of its own location
npts AS (
  SELECT s.fd_id, left(n.cbfips, 5) AS county_fips, s.flood_band, s.geometry AS geom
  FROM lake.structures_master s
  JOIN lake.silver_usace_nsi_structures n USING (fd_id)
  WHERE s.in_aoi AND NOT s.is_phantom
),
n_inside AS (
  SELECT p.fd_id, u.unit_id
  FROM npts p
  JOIN units u ON ST_Intersects(u.geom, p.geom)
  QUALIFY row_number() OVER (PARTITION BY p.fd_id ORDER BY u.unit_id) = 1
),
n_nearest AS (
  SELECT m.fd_id, u.unit_id
  FROM (SELECT p.* FROM npts p ANTI JOIN n_inside i USING (fd_id)) m
  JOIN units u ON u.county_fips = m.county_fips
  QUALIFY row_number() OVER (
            PARTITION BY m.fd_id
            ORDER BY ST_Distance(ST_Transform(m.geom, 'EPSG:4326', 'EPSG:5070', always_xy := true), u.geom_m),
                     u.unit_id) = 1
),
n_assigned AS (
  SELECT fd_id, unit_id FROM n_inside
  UNION ALL
  SELECT fd_id, unit_id FROM n_nearest
),
n_agg AS (
  SELECT a.unit_id, p.flood_band, count(*) AS n_nsi_points
  FROM npts p
  JOIN n_assigned a USING (fd_id)
  GROUP BY a.unit_id, p.flood_band
),
-- every unit x every band, zeros where there is nothing
grid AS (
  SELECT u.unit_type, u.unit_id, u.unit_name, u.unit_kind, u.county_fips, b.flood_band,
         coalesce(a.buildings, 0) AS buildings,
         coalesce(a.res_buildings, 0) AS res_buildings,
         coalesce(a.matched_buildings, 0) AS matched_buildings,
         coalesce(a.val_struct, 0) AS val_struct,
         coalesce(a.pop_night_u65, 0) AS pop_night_u65,
         coalesce(a.pop_night_o65, 0) AS pop_night_o65,
         coalesce(a.n_nsi_linked, 0) AS n_nsi_linked,
         coalesce(n.n_nsi_points, 0) AS n_nsi_points
  FROM units u
  CROSS JOIN bands b
  LEFT JOIN b_agg a ON a.unit_id = u.unit_id AND a.flood_band = b.flood_band
  LEFT JOIN n_agg n ON n.unit_id = u.unit_id AND n.flood_band = b.flood_band
)
SELECT unit_type, unit_id, unit_name, unit_kind, county_fips, flood_band,
       buildings, res_buildings, matched_buildings, val_struct,
       pop_night_u65, pop_night_o65, n_nsi_linked, n_nsi_points,
       buildings / nullif(sum(buildings) OVER w, 0) AS buildings_share,
       res_buildings / nullif(sum(res_buildings) OVER w, 0) AS res_buildings_share,
       matched_buildings / nullif(sum(matched_buildings) OVER w, 0) AS matched_buildings_share,
       val_struct / nullif(sum(val_struct) OVER w, 0) AS val_struct_share,
       pop_night_u65 / nullif(sum(pop_night_u65) OVER w, 0) AS pop_night_u65_share,
       pop_night_o65 / nullif(sum(pop_night_o65) OVER w, 0) AS pop_night_o65_share
FROM grid
WINDOW w AS (PARTITION BY unit_type, unit_id ORDER BY flood_band ROWS BETWEEN UNBOUNDED PRECEDING AND UNBOUNDED FOLLOWING)   -- fixed order, so the float sums are the same every run
ORDER BY unit_type, unit_id, flood_band;
