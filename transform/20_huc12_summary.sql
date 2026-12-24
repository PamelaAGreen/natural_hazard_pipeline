-- transform/20_huc12_summary.sql
-- WHAT: one row per HUC12 watershed (grain key: huc12), with its stream and
--   coastal gauge counts and its structures split into three flood bands:
--   SFHA, 0.2 PCT and OUTSIDE. All 76 HUC12s are kept; one with no gauges or
--   no structures gets 0.
--
-- COLUMNS:
--   huc12, name, areasqkm   carried from lake.silver_usgs_wbd_huc12
--   n_gauges_stream         gauges with site_type_code ST or ST-TS
--   n_gauges_coastal        gauges with site_type_code OC-CO
--   For structures, the same five measures for each band, with the prefix
--   sfha_, pct02_ or out_:
--   *n_struct               number of structures
--   *val_struct             sum of val_struct
--   *val_cont               sum of val_cont
--   *pop_night              sum of pop2amu65 + pop2amo65 (2 AM population,
--                           under 65 plus 65 and over)
--   *pop_day                sum of pop2pmu65 + pop2pmo65 (2 PM population,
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
-- FLOOD BANDS (design, verbatim): the band is flood_band from
--   lake.structures_master (set in transform 10), so it is not recomputed here:
--   - sfha_: flood_band = 'SFHA' (fema_sfha = 'T');
--   - pct02_: flood_band = '0.2 PCT' (shaded X, including levee areas, which
--     FEMA maps as shaded X);
--   - out_: flood_band = 'OUTSIDE', outside both: minimal-hazard X and points
--     in no FEMA polygon.
--   The 0.2% annual-chance ("500-year") extent is sfha_ plus pct02_. The three
--   bands together are every structure that passes the filters above, because
--   flood_band is never NULL.
--
-- WHY THE NON-SFHA BANDS GET THEIR OWN COLUMNS (design, verbatim): structures
--   outside the SFHA are kept, not dropped, as their own columns. They can
--   still flood in larger storms, but they are not covered by FEMA flood
--   insurance requirements. The gauges in these subbasins matter for storms
--   whose impacts reach beyond the SFHA.
--
-- The DOUBLE value sums are ordered by fd_id (sum(x ORDER BY fd_id)): a float
-- sum in parallel has no fixed order, so the last digits changed from run to
-- run. Ordered, the same input gives the same table every time.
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
         count(*) FILTER (WHERE flood_band = 'SFHA') AS sfha_n_struct,
         sum(val_struct ORDER BY fd_id) FILTER (WHERE flood_band = 'SFHA') AS sfha_val_struct,
         sum(val_cont ORDER BY fd_id) FILTER (WHERE flood_band = 'SFHA') AS sfha_val_cont,
         sum(pop2amu65 + pop2amo65) FILTER (WHERE flood_band = 'SFHA') AS sfha_pop_night,
         sum(pop2pmu65 + pop2pmo65) FILTER (WHERE flood_band = 'SFHA') AS sfha_pop_day,
         count(*) FILTER (WHERE flood_band = '0.2 PCT') AS pct02_n_struct,
         sum(val_struct ORDER BY fd_id) FILTER (WHERE flood_band = '0.2 PCT') AS pct02_val_struct,
         sum(val_cont ORDER BY fd_id) FILTER (WHERE flood_band = '0.2 PCT') AS pct02_val_cont,
         sum(pop2amu65 + pop2amo65) FILTER (WHERE flood_band = '0.2 PCT') AS pct02_pop_night,
         sum(pop2pmu65 + pop2pmo65) FILTER (WHERE flood_band = '0.2 PCT') AS pct02_pop_day,
         count(*) FILTER (WHERE flood_band = 'OUTSIDE') AS out_n_struct,
         sum(val_struct ORDER BY fd_id) FILTER (WHERE flood_band = 'OUTSIDE') AS out_val_struct,
         sum(val_cont ORDER BY fd_id) FILTER (WHERE flood_band = 'OUTSIDE') AS out_val_cont,
         sum(pop2amu65 + pop2amo65) FILTER (WHERE flood_band = 'OUTSIDE') AS out_pop_night,
         sum(pop2pmu65 + pop2pmo65) FILTER (WHERE flood_band = 'OUTSIDE') AS out_pop_day
  FROM lake.structures_master
  WHERE in_aoi AND NOT is_phantom AND huc12 IS NOT NULL
  GROUP BY huc12
)
SELECT h.huc12, h.name, h.areasqkm,
       coalesce(g.n_gauges_stream, 0)::BIGINT AS n_gauges_stream,
       coalesce(g.n_gauges_coastal, 0)::BIGINT AS n_gauges_coastal,
       coalesce(s.sfha_n_struct, 0)::BIGINT AS sfha_n_struct,
       coalesce(s.sfha_val_struct, 0)::DOUBLE AS sfha_val_struct,
       coalesce(s.sfha_val_cont, 0)::DOUBLE AS sfha_val_cont,
       coalesce(s.sfha_pop_night, 0)::BIGINT AS sfha_pop_night,
       coalesce(s.sfha_pop_day, 0)::BIGINT AS sfha_pop_day,
       coalesce(s.pct02_n_struct, 0)::BIGINT AS pct02_n_struct,
       coalesce(s.pct02_val_struct, 0)::DOUBLE AS pct02_val_struct,
       coalesce(s.pct02_val_cont, 0)::DOUBLE AS pct02_val_cont,
       coalesce(s.pct02_pop_night, 0)::BIGINT AS pct02_pop_night,
       coalesce(s.pct02_pop_day, 0)::BIGINT AS pct02_pop_day,
       coalesce(s.out_n_struct, 0)::BIGINT AS out_n_struct,
       coalesce(s.out_val_struct, 0)::DOUBLE AS out_val_struct,
       coalesce(s.out_val_cont, 0)::DOUBLE AS out_val_cont,
       coalesce(s.out_pop_night, 0)::BIGINT AS out_pop_night,
       coalesce(s.out_pop_day, 0)::BIGINT AS out_pop_day,
       h.geometry
FROM lake.silver_usgs_wbd_huc12 h
LEFT JOIN g ON g.huc12 = h.huc12
LEFT JOIN s ON s.huc12 = h.huc12
ORDER BY h.huc12;
