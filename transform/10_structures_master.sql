-- transform/10_structures_master.sql
-- WHAT: one row per NSI structure (grain key: fd_id), with its nearest
--   Overture building. Every NSI point is kept; nothing is dropped.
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
--   occtype, val_struct, val_cont, found_ht, num_story, firmzone, geometry
--                carried from NSI as they are
--   Phantoms are flagged, not dropped.
--
-- WHY EACH SOURCE WINS (survivorship):
--   NSI wins every attribute and the geometry (the structure inventory is
--   the table's subject). Overture supplies only building_id and
--   dist_ovt_m.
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
  SELECT fd_id, ftprntid, occtype, val_struct, val_cont, found_ht, num_story, firmzone, geometry,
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
)
SELECT n.fd_id,
       CASE WHEN b.d <= p.near_m THEN b.building_id END AS building_id,
       b.d AS dist_ovt_m,
       coalesce(lower(n.ftprntid) LIKE 'none%', false) AS no_fp,
       coalesce(lower(n.ftprntid) LIKE 'none%', false) AND (b.d IS NULL OR b.d > p.near_m) AS is_phantom,
       n.occtype, n.val_struct, n.val_cont, n.found_ht, n.num_story, n.firmzone,
       n.geometry
FROM nsi n
CROSS JOIN params p
LEFT JOIN best b USING (fd_id)
ORDER BY n.fd_id;
