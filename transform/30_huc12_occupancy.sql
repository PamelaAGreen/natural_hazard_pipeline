-- transform/30_huc12_occupancy.sql
-- WHAT: structures by occupancy group within each HUC12 and flood band.
--
-- GRAIN (design, verbatim): one row per huc12 x flood_band x occ_group (grain
--   key: those three columns together). Only combinations that exist get a
--   row, so a HUC12 with no school in the SFHA has no EDU1 / SFHA row.
--
-- WHY LONG, NOT WIDE: a new occupancy group becomes a new row, not a new
--   column, so the table keeps its shape and no query or downstream join has
--   to change when a group is added. huc12_summary is the wide table (one row
--   per HUC12); this is the long companion. It has no geometry: join to
--   huc12_summary on huc12 to map it.
--
-- COLUMNS:
--   huc12, flood_band       as in lake.structures_master (flood_band: SFHA,
--                           0.2 PCT or OUTSIDE)
--   occ_group               see below
--   n_struct                number of structures
--   val_struct, val_cont    sum of val_struct, sum of val_cont
--   pop2amu65, pop2amo65    sum of the 2 AM population, under 65 and 65+
--   pop2pmu65, pop2pmo65    sum of the 2 PM population, under 65 and 65+
--
-- OCC_GROUP (design, verbatim): the base occtype code, the part before the
--   first '-' (so RES1-2SNB is RES1). If the base code is one of the six
--   below, occ_group is that code; everything else is OTHER.
--   - EDU1   schools and libraries
--   - RES6   nursing homes
--   - COM6   hospitals
--   - RES5   dormitories and prisons
--   - RES2   manufactured homes
--   - GOV2   emergency response
--   - OTHER  everything else
--   The six groups do not overlap (each base code is in at most one group), so
--   OTHER plus the six add up to the huc12_summary totals for each HUC12 and
--   band: n_struct, val_struct, val_cont, pop_night (pop2amu65 + pop2amo65)
--   and pop_day (pop2pmu65 + pop2pmo65).
--
-- POPULATION CAVEATS (design, verbatim):
--   - EDU1 population includes staff, so it is reported as under and over 65,
--     not as children.
--   - The NSI students and disability fields are not used: students is
--     inconsistent across school buildings, and the disability fields are
--     county rates that don't fit HUC12 boundaries.
--
-- SOURCE (design, verbatim): lake.structures_master only, no new spatial join.
--   Same filters as huc12_summary: in_aoi and NOT is_phantom (and a non-NULL
--   huc12, as there). flood_band is the one set in transform 10, not
--   recomputed here.
--
-- Reads lake tables only. Counts and sums only, so no measuring in
-- measure_crs. Sums are BIGINT (counts, population) or DOUBLE (values).
CREATE OR REPLACE TABLE lake.huc12_occupancy AS
SELECT huc12,
       flood_band,
       CASE WHEN split_part(occtype, '-', 1) IN ('EDU1', 'RES6', 'COM6', 'RES5', 'RES2', 'GOV2')
            THEN split_part(occtype, '-', 1)
            ELSE 'OTHER' END AS occ_group,
       count(*)::BIGINT AS n_struct,
       sum(val_struct)::DOUBLE AS val_struct,
       sum(val_cont)::DOUBLE AS val_cont,
       sum(pop2amu65)::BIGINT AS pop2amu65,
       sum(pop2amo65)::BIGINT AS pop2amo65,
       sum(pop2pmu65)::BIGINT AS pop2pmu65,
       sum(pop2pmo65)::BIGINT AS pop2pmo65
FROM lake.structures_master
WHERE in_aoi AND NOT is_phantom AND huc12 IS NOT NULL
GROUP BY huc12, flood_band, occ_group
ORDER BY huc12, flood_band, occ_group;
