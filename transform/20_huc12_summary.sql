-- transform/20_huc12_summary.sql
-- WHAT: one row per HUC12 watershed (grain key: huc12), with its stream and
--   coastal gauge counts and its structures split inside / outside the SFHA.
--   All 76 HUC12s are kept; one with no gauges or no structures gets 0.
--
-- COLUMNS:
--   huc12, name, areasqkm   carried from lake.silver_usgs_wbd_huc12
--   n_gauges_stream         gauges with site_type_code ST or ST-TS
--   n_gauges_coastal        gauges with site_type_code OC-CO
--   For structures, each measure twice, suffix _in_sfha and _out_sfha:
--   n_struct_*              number of structures
--   val_struct_*            sum of val_struct
--   val_cont_*              sum of val_cont
--   pop_night_*             sum of pop2amu65 + pop2amo65 (2 AM population,
--                           under 65 plus 65 and over)
--   pop_day_*               sum of pop2pmu65 + pop2pmo65 (2 PM population,
--                           under 65 plus 65 and over)
--   geometry                carried from the HUC12
--
-- GAUGES (design, verbatim): from lake.silver_usgs_gauge_locations, a gauge
--   belongs to the HUC12 its point is ST_Within (a containment test, so it
--   is run in the stored 4326). Two counts:
--   - n_gauges_stream: site_type_code ST (Stream) and ST-TS (Tidal stream),
--     which measure river flow.
--   - n_gauges_coastal: site_type_code OC-CO (Coastal), which measures tide
--     and storm surge.
--   Ocean (OC) is left out. A gauge point falls in exactly one HUC12 (checked
--   at design time: 507 of 507), so no gauge is counted twice.
--
-- STRUCTURES (design, verbatim): from lake.structures_master, only in_aoi and
--   NOT is_phantom. A structure belongs to the HUC12 in its huc12 column (set
--   in transform 10). in_aoi leaves out the Connecticut and Massachusetts
--   structures that NSI's bounding rectangle pulls in. is_phantom leaves out
--   points with no building footprint that sit farther than near_m from any
--   building, which are more likely a building Overture lacks than a real
--   structure at that point.
--
-- SFHA (design, verbatim): inside the SFHA means fema_sfha = 'T'; everything
--   else is outside. That includes 'F' and a NULL fema_sfha (a point in no
--   FEMA polygon), so inside + outside is every structure that passes the
--   filters above.
--
-- WHY OUTSIDE-SFHA STRUCTURES GET THEIR OWN COLUMNS (design, verbatim):
--   structures outside the SFHA are kept, not dropped, as their own columns.
--   They can still flood in larger storms, but they are not covered by FEMA
--   flood insurance requirements. The gauges in these subbasins matter for
--   storms whose impacts reach beyond the SFHA.
--
-- Reads lake tables only. Counts and sums only, so no measuring in
-- measure_crs. Sums are BIGINT (counts, population) or DOUBLE (values).
CREATE OR REPLACE TABLE lake.huc12_summary AS
WITH g AS (
  SELECT h.huc12,
         count(*) FILTER (WHERE gl.site_type_code IN ('ST', 'ST-TS')) AS n_gauges_stream,
         count(*) FILTER (WHERE gl.site_type_code = 'OC-CO') AS n_gauges_coastal
  FROM lake.silver_usgs_wbd_huc12 h
  JOIN lake.silver_usgs_gauge_locations gl ON ST_Within(gl.geometry, h.geometry)
  GROUP BY h.huc12
),
s AS (
  SELECT huc12,
         count(*) FILTER (WHERE fema_sfha = 'T') AS n_struct_in_sfha,
         sum(val_struct) FILTER (WHERE fema_sfha = 'T') AS val_struct_in_sfha,
         sum(val_cont) FILTER (WHERE fema_sfha = 'T') AS val_cont_in_sfha,
         sum(pop2amu65 + pop2amo65) FILTER (WHERE fema_sfha = 'T') AS pop_night_in_sfha,
         sum(pop2pmu65 + pop2pmo65) FILTER (WHERE fema_sfha = 'T') AS pop_day_in_sfha,
         count(*) FILTER (WHERE fema_sfha IS DISTINCT FROM 'T') AS n_struct_out_sfha,
         sum(val_struct) FILTER (WHERE fema_sfha IS DISTINCT FROM 'T') AS val_struct_out_sfha,
         sum(val_cont) FILTER (WHERE fema_sfha IS DISTINCT FROM 'T') AS val_cont_out_sfha,
         sum(pop2amu65 + pop2amo65) FILTER (WHERE fema_sfha IS DISTINCT FROM 'T') AS pop_night_out_sfha,
         sum(pop2pmu65 + pop2pmo65) FILTER (WHERE fema_sfha IS DISTINCT FROM 'T') AS pop_day_out_sfha
  FROM lake.structures_master
  WHERE in_aoi AND NOT is_phantom AND huc12 IS NOT NULL
  GROUP BY huc12
)
SELECT h.huc12, h.name, h.areasqkm,
       coalesce(g.n_gauges_stream, 0)::BIGINT AS n_gauges_stream,
       coalesce(g.n_gauges_coastal, 0)::BIGINT AS n_gauges_coastal,
       coalesce(s.n_struct_in_sfha, 0)::BIGINT AS n_struct_in_sfha,
       coalesce(s.val_struct_in_sfha, 0)::DOUBLE AS val_struct_in_sfha,
       coalesce(s.val_cont_in_sfha, 0)::DOUBLE AS val_cont_in_sfha,
       coalesce(s.pop_night_in_sfha, 0)::BIGINT AS pop_night_in_sfha,
       coalesce(s.pop_day_in_sfha, 0)::BIGINT AS pop_day_in_sfha,
       coalesce(s.n_struct_out_sfha, 0)::BIGINT AS n_struct_out_sfha,
       coalesce(s.val_struct_out_sfha, 0)::DOUBLE AS val_struct_out_sfha,
       coalesce(s.val_cont_out_sfha, 0)::DOUBLE AS val_cont_out_sfha,
       coalesce(s.pop_night_out_sfha, 0)::BIGINT AS pop_night_out_sfha,
       coalesce(s.pop_day_out_sfha, 0)::BIGINT AS pop_day_out_sfha,
       h.geometry
FROM lake.silver_usgs_wbd_huc12 h
LEFT JOIN g ON g.huc12 = h.huc12
LEFT JOIN s ON s.huc12 = h.huc12
ORDER BY h.huc12;
