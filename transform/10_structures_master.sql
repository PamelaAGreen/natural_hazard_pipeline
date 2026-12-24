-- transform/10_structures_master.sql
-- WHAT: one row per NSI structure (grain key: fd_id), with its nearest
--   Overture building, the HUC12 it sits in, its NSI population counts, and
--   its flood band.
--   Every NSI point is kept; nothing is dropped.
--
-- MATCHING (design, verbatim):
--   Each point gets its nearest Overture building, measured in measure_crs
--   (EPSG:5070, configs/_aoi.yaml), searching within 100 m. Outbuildings are
--   excluded from matching: shed, garage, garages, carport, outbuilding,
--   roof, shelter, pavilion, hut, kiosk, toilets. NULL class and all other
--   classes count, since NSI includes residential and agricultural
--   structures. Ties go to the lowest building id, so the result is the same
--   every run.
--
-- COLUMNS:
--   fd_id        NSI structure id (grain key)
--   building_id  matched Overture id; NULL if the nearest building is
--                farther than near_m
--   dist_ovt_m   distance in metres to the nearest building (0 = inside);
--                NULL if none within 100 m
--   no_fp        ftprntid starts with 'none' (case-insensitive)
--   is_phantom   no_fp AND (dist_ovt_m IS NULL OR dist_ovt_m > near_m)
--   occtype, val_struct, val_cont, found_ht, num_story, firmzone
--                carried from NSI as they are
--   fema_zone    FLD_ZONE of the FEMA flood hazard polygon the point falls in;
--                NULL if it falls in none (two meanings, see FEMA below)
--   fema_sfha    SFHA_TF of that same polygon ('T' = special flood hazard
--                area); NULL whenever fema_zone is NULL
--   fema_subty   ZONE_SUBTY of that same polygon (for example 'FLOODWAY' or
--                '0.2 PCT ANNUAL CHANCE FLOOD HAZARD'); NULL when the polygon
--                has no subtype or the point is in no polygon
--   flood_band   'SFHA', '0.2 PCT' or 'OUTSIDE'; never NULL (see FLOOD BAND)
--   in_aoi       true when the structure's county (the first 5 digits of
--                cbfips) is one of the county_fips in configs/_aoi.yaml,
--                false otherwise; never NULL
--   huc12        12-digit code of the USGS watershed (HUC12) polygon the point
--                falls in (lake.silver_usgs_wbd_huc12); NULL if it falls in none
--   pop2amu65    NSI estimated people in the structure at 2 AM (night), under 65
--   pop2amo65    NSI estimated people in the structure at 2 AM (night), 65 and over
--   pop2pmu65    NSI estimated people in the structure at 2 PM (day), under 65
--   pop2pmo65    NSI estimated people in the structure at 2 PM (day), 65 and over
--                (u65 = under 65, o65 = 65 and over; the four are carried from
--                NSI as they are)
--   geometry     carried from NSI as it is
--   Phantoms are flagged, not dropped.
--
-- WHY EACH SOURCE WINS (survivorship):
--   NSI wins every attribute and the geometry (the structure inventory is
--   the table's subject). Overture supplies only building_id and
--   dist_ovt_m. FEMA (lake.silver_fema_nfhl) supplies only fema_zone and
--   fema_sfha.
--
-- FEMA (design, verbatim): the current flood zone comes from the FEMA
--   polygon the NSI point falls in (ST_Intersects; a containment test, so it
--   is run in the stored 4326). If a point falls in more than one polygon,
--   the most hazardous zone wins: V zones, then A zones, then everything
--   else; then the lowest FLD_AR_ID. So there is exactly one row per fd_id.
--   V zones are FLD_ZONE like 'V%'. A zones are A, AE, AH, AO, AR and A99
--   (matched exactly: FEMA also uses the zone name 'AREA NOT INCLUDED',
--   which must not rank as an A zone). Points in no polygon get NULL.
--   Phantom or not, every point is kept.
--   A NULL fema_zone has TWO meanings, and this table does not tell them
--   apart:
--     1. The point is outside the AOI counties. The AOI is a bounding
--        rectangle that can clip neighbouring counties and states into NSI,
--        but FEMA is downloaded only for the AOI counties
--        (configs/_aoi.yaml). In the Rhode Island example, 138,977 of the
--        138,987 NULLs at design time were in Connecticut (planning regions
--        09150, 09180) or Massachusetts (25005, 25021, 25027), by NSI cbfips.
--     2. The point is in an AOI county but in no FEMA polygon: 10 points at
--        design time in the Rhode Island example (1 in county 44001, 9 in
--        44007).
--   Checked in dev before promotion: no point fell in two or more polygons,
--   so the ranking rule has not yet decided a case. Against NSI's own
--   firmzone, 361,521 of the 361,820 comparable points agree (99.92%); all
--   299 disagreements are at the X / A or AE boundary, none involve V zones.
--   fema_sfha was 'T' for every A, AE, AO and VE point and 'F' for every X.
--
-- FLOOD BAND (design, verbatim): fema_subty comes from the same FEMA polygon
--   that gives fema_zone (no new join). flood_band:
--   - 'SFHA' when fema_sfha = 'T';
--   - '0.2 PCT' when fema_zone = 'X' and fema_subty is '0.2 PCT ANNUAL CHANCE
--     FLOOD HAZARD' or 'AREA WITH REDUCED FLOOD RISK DUE TO LEVEE';
--   - 'OUTSIDE' for everything else, including no FEMA polygon.
--   The 0.2% annual-chance ("500-year") extent is the SFHA plus shaded X, that
--   is, the first two bands together. Levee areas count as shaded X because
--   FEMA maps them that way. The band matters because structures outside the
--   SFHA can still flood in larger storms. The polygon-ranking rule above is
--   unchanged and does not look at the subtype; no point fell in two or more
--   polygons at design time, so the chosen polygon is the only one.
--
-- in_aoi (design, verbatim): true when the structure's county (the first 5
--   digits of cbfips) is one of the AOI counties, false otherwise. The AOI
--   counties are read from lake.silver_tiger_counties, which config 06 fills
--   with exactly the county_fips in configs/_aoi.yaml and the nightly run
--   refreshes, so nothing is typed here and the table follows the AOI. (The
--   county codes in that table are GEOID.) For the Rhode Island example they
--   are 44001, 44003, 44005, 44007 and 44009.
--   NSI's AOI is a bounding rectangle, so it also holds structures in
--   neighbouring counties and states (in the Rhode Island example,
--   Connecticut and Massachusetts); in_aoi marks them. At design time: 361,817
--   structures true ($173.39B val_struct), 139,027 false ($68.02B), of
--   241.41B in all 500,844 rows. cbfips is a 15-character string with no
--   NULLs, so the first 5 characters are always the county code.
--   in_aoi false does not guarantee a NULL fema_zone: 50 out-of-state
--   structures near the border fall inside a FEMA polygon of an AOI county and
--   have a zone. in_aoi true with a NULL fema_zone is the 10 genuine gaps.
--
-- HUC12 (design, verbatim): the watershed comes from the HUC12 polygon the NSI
--   point falls in, by ST_Within on the point (a containment test, so it is run
--   in the stored 4326, like FEMA). One point, so one watershed. There is NO
--   tie rule: HUC12 polygons do not overlap (checked at design time: of 193
--   touching pairs, only 2 had any overlap, the largest 0.2 m2), so a point can
--   match at most one polygon, and at design time every structure fell in
--   exactly one (361,817 in_aoi, 139,027 not). A LEFT JOIN keeps every
--   structure; a point in no HUC12 gets a NULL huc12. ST_Within is false for a
--   point exactly on a polygon edge, which would also give NULL; none did.
--
-- POPULATION (design, verbatim): pop2amu65, pop2amo65, pop2pmu65 and pop2pmo65
--   come from lake.silver_usace_nsi_structures, the same row as the structure
--   (fd_id is unique there), so they are carried in the nsi step and need no
--   second join. 2 AM is the night population, 2 PM the day population; u65 is
--   under 65, o65 is 65 and over. No NULLs at design time. At design time the
--   in_aoi totals were 2 AM: 932,301 under 65 and 203,933 over; 2 PM: 897,999
--   under and 196,934 over.
--
-- near_m = 20 m, fixed. About the 98th percentile (21.2 m) of distances for
-- points with a real footprint id (ftprntid not starting with 'none',
-- measured over the 492,336 that have a building within 100 m); beyond it,
-- distances spread thinly to 100 m, so a point is more likely a building
-- Overture lacks than an offset point. At 20 m, 2,139 of the 7,128 'none'
-- points are flagged as phantoms (recorded at design time).
-- NSI FAQ: https://www.hec.usace.army.mil/confluence/nsi/technicalreferences/latest/frequently-asked-questions
--
-- Reads lake tables only. Distances are measured in EPSG:5070, never in the
-- stored 4326. A 250 m grid keeps the search from being a cross join.
CREATE OR REPLACE TABLE lake.structures_master AS
WITH params AS (
  SELECT 20.0 AS near_m, 100.0 AS search_m, 250.0 AS cell_m
),
nsi AS (
  SELECT fd_id, ftprntid, cbfips, occtype, val_struct, val_cont, found_ht, num_story, firmzone,
         pop2amu65, pop2amo65, pop2pmu65, pop2pmo65, geometry,
         ST_Transform(geometry, 'EPSG:4326', 'EPSG:5070', always_xy := true) AS g
  FROM lake.silver_usace_nsi_structures
),
pts AS (     -- each point with its grid cell
  SELECT n.fd_id, n.g,
         floor(ST_X(n.g) / p.cell_m)::INT AS cx, floor(ST_Y(n.g) / p.cell_m)::INT AS cy
  FROM nsi n CROSS JOIN params p
),
bld AS (     -- building boxes grown by the search distance
  SELECT b.id, b.g,
         ST_XMin(b.g) - p.search_m AS x0, ST_XMax(b.g) + p.search_m AS x1,
         ST_YMin(b.g) - p.search_m AS y0, ST_YMax(b.g) + p.search_m AS y1,
         p.cell_m
  FROM (SELECT id, ST_Transform(geometry, 'EPSG:4326', 'EPSG:5070', always_xy := true) AS g
        FROM lake.silver_overture_buildings
        WHERE class IS NULL OR class NOT IN
          ('shed', 'garage', 'garages', 'carport', 'outbuilding', 'roof', 'shelter',
           'pavilion', 'hut', 'kiosk', 'toilets')) b
  CROSS JOIN params p
),
bcell AS (   -- every grid cell a grown building box touches
  SELECT id, cx,
         unnest(range(floor(y0 / cell_m)::INT, floor(y1 / cell_m)::INT + 1)) AS cy
  FROM (SELECT id, y0, y1, cell_m,
               unnest(range(floor(x0 / cell_m)::INT, floor(x1 / cell_m)::INT + 1)) AS cx
        FROM bld)
),
cand AS (
  SELECT fd_id, id, d FROM (
    SELECT p.fd_id, b.id, ST_Distance(p.g, b.g) AS d
    FROM pts p
    JOIN bcell c ON p.cx = c.cx AND p.cy = c.cy
    JOIN bld b ON b.id = c.id
    WHERE ST_X(p.g) BETWEEN b.x0 AND b.x1 AND ST_Y(p.g) BETWEEN b.y0 AND b.y1
  )
  WHERE d <= (SELECT search_m FROM params)
),
best AS (    -- nearest building per point; ties to the lowest id
  SELECT fd_id, id AS building_id, d
  FROM cand
  QUALIFY row_number() OVER (PARTITION BY fd_id ORDER BY d, id) = 1
),
fz AS (      -- the FEMA polygon each point falls in; most hazardous wins
  SELECT fd_id, FLD_ZONE AS fema_zone, SFHA_TF AS fema_sfha, ZONE_SUBTY AS fema_subty
  FROM (SELECT n.fd_id, f.FLD_ZONE, f.SFHA_TF, f.ZONE_SUBTY, f.FLD_AR_ID
        FROM nsi n
        JOIN lake.silver_fema_nfhl f
          ON f.bbox.xmin <= ST_X(n.geometry) AND f.bbox.xmax >= ST_X(n.geometry)
         AND f.bbox.ymin <= ST_Y(n.geometry) AND f.bbox.ymax >= ST_Y(n.geometry)
         AND ST_Intersects(f.geometry, n.geometry))
  QUALIFY row_number() OVER (
            PARTITION BY fd_id
            ORDER BY CASE WHEN FLD_ZONE LIKE 'V%' THEN 1
                          WHEN regexp_matches(FLD_ZONE, '^A(E|H|O|R|99)?$') THEN 2
                          ELSE 3 END,
                     FLD_AR_ID) = 1
),
hz AS (      -- the HUC12 polygon each point falls in (no overlaps, so at most one)
  SELECT n.fd_id, h.huc12
  FROM nsi n
  JOIN lake.silver_usgs_wbd_huc12 h
    ON h.bbox.xmin <= ST_X(n.geometry) AND h.bbox.xmax >= ST_X(n.geometry)
   AND h.bbox.ymin <= ST_Y(n.geometry) AND h.bbox.ymax >= ST_Y(n.geometry)
   AND ST_Within(n.geometry, h.geometry)
)
SELECT n.fd_id,
       CASE WHEN b.d <= p.near_m THEN b.building_id END AS building_id,
       b.d AS dist_ovt_m,
       coalesce(lower(n.ftprntid) LIKE 'none%', false) AS no_fp,
       coalesce(lower(n.ftprntid) LIKE 'none%', false) AND (b.d IS NULL OR b.d > p.near_m) AS is_phantom,
       n.occtype, n.val_struct, n.val_cont, n.found_ht, n.num_story, n.firmzone,
       fz.fema_zone, fz.fema_sfha, fz.fema_subty,
       CASE WHEN fz.fema_sfha = 'T' THEN 'SFHA'
            WHEN fz.fema_zone = 'X' AND fz.fema_subty IN
                 ('0.2 PCT ANNUAL CHANCE FLOOD HAZARD', 'AREA WITH REDUCED FLOOD RISK DUE TO LEVEE')
                 THEN '0.2 PCT'
            ELSE 'OUTSIDE' END AS flood_band,
       coalesce(left(n.cbfips, 5) IN (SELECT GEOID FROM lake.silver_tiger_counties), false) AS in_aoi,
       hz.huc12,
       n.pop2amu65, n.pop2amo65, n.pop2pmu65, n.pop2pmo65,
       n.geometry
FROM nsi n
CROSS JOIN params p
LEFT JOIN best b USING (fd_id)
LEFT JOIN fz ON fz.fd_id = n.fd_id
LEFT JOIN hz ON hz.fd_id = n.fd_id
ORDER BY n.fd_id;
