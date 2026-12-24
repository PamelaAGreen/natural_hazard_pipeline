-- transform/64_unit_flood_summary.sql
-- WHAT: one row per reporting unit (grain key: unit_type, unit_id): the town
--   summary behind the map. It joins flood exposure (transform 61), NFIP
--   policies in force (transform 63) and NFIP claims (transform 62). There are
--   one row per town (unit_type 'county_subdivision') and one row per county
--   with something not assigned to a town (unit_type 'county_unassigned').
--
-- PURPOSE: for each municipality, how many buildings, homes, dollars of
--   structure value and people sit in the 100-year and 500-year flood zones,
--   how many flood insurance policies exist beside them, what flood claims
--   have paid, and how the policy count has moved. It is built to be shown,
--   so every measure below carries the label the map uses.
--
-- SOURCES: lake.unit_flood_exposure (61), lake.unit_nfip_policies (63),
--   lake.unit_nfip_claims (62), and lake.reporting_units (59) for the unit
--   names and geometry. Reads lake tables only. Nothing is measured in space,
--   so no measure_crs.
--
-- EXPOSURE (towns only; NULL on the county rows). Bands of transform 61:
--   100-year = flood_band 'SFHA'; additional 500-year = '0.2 PCT' (it
--   excludes the 100-year zone); 500-year total = the two added. OUTSIDE is
--   not carried. For each of the five measures there are three columns with
--   the suffixes _100, _add500 and _500:
--   buildings_*     buildings. Map label: "Buildings in the 100-year /
--                   additional 500-year / 500-year flood zone"
--   res_buildings_* residential or mixed buildings. "Homes (residential or
--                   mixed buildings) in ..."
--   value_*         structure value, dollars (NSI, matched buildings only).
--                   "Structure value in ..."
--   people_*        people at night, all ages (pop_night_u65 + pop_night_o65).
--                   "People at night in ..."
--   people_o65_*    people at night, 65 and over. "People 65 and over at night
--                   in ..."
--   TOTALS AND SHARES (added for the map, so no rule is computed in the
--   browser). buildings_all, people_all and value_all are the town's totals
--   over ALL bands, OUTSIDE included (the same measures as above). For
--   buildings, people and value there are nine shares, in percent (0 to 100):
--   <measure>_100_share, <measure>_add500_share and <measure>_500_share =
--   100 x the band's amount / the town's total (buildings_all, people_all,
--   value_all). NULL when the total is 0, and on the county rows. Map labels:
--   "Share of the town's buildings (people, structure value) in the ... zone".
--   They let a small town and a large one be compared: a count follows the
--   size of the town, a share does not.
--   Caveats: value is the NSI structure value of buildings matched to an NSI
--   point, so unmatched buildings add nothing. People are NSI night-time
--   (2 a.m.) estimates for the structure, not a count of residents. A building
--   is in a zone if any part of its outline touches it (FEMA's any-part rule,
--   transform 40). The 500-year total is the 100-year plus the additional
--   500-year band.
--
-- POLICIES (design, verbatim; from transform 63). ref_date is its reference
--   date (computed from the data there; 2026-09-30 for Rhode Island today) and
--   first_date is the first date of its series (2010-12-31). Both are columns,
--   not typed here. Policies are weighted by the tract weights, so they can be
--   fractional.
--   policies_ref        policies in force on ref_date. "Policies in force"
--   policies_sfha_ref   of those, policies rated in an A or V zone. "Policies
--                       in force in the 100-year zone (rated)"
--   policies_first      policies in force on first_date
--   policies_change     policies_ref - policies_first
--   policies_change_pct 100 x policies_change / policies_first; NULL when
--                       policies_first is under 50 (a percentage on a handful
--                       of policies swings too far: Hopkinton goes from 1 to
--                       17 policies, +1,585%, and Central Falls from 15 to 59,
--                       +293%), and NULL on the county rows (see NOT-ASSIGNED
--                       ROWS). policies_change and the counts are always
--                       carried. Map label: "Change in policies in force,
--                       first date to reference date"
--   Caveats: the first date may be low by up to about 1% (long terms written
--   before the data starts, see transform 63). The weights are fixed on
--   today's structures, so a town's change is its tracts' change. In force
--   excludes terms cancelled by the date.
--
-- INSURANCE RATIO (design, verbatim):
--   policies_per_100_buildings_100 = 100 x policies_sfha_ref / buildings_100.
--   It is NULL when there are fewer than 50 buildings in the 100-year zone
--   (buildings_100 < 50), because a ratio on a handful of buildings swings
--   too far. The raw counts (buildings_100, policies_sfha_ref) are always
--   carried, ratio or not. Map label: "NFIP policies in force per 100
--   buildings in the 100-year zone".
--   WHAT IT IS: a ratio of policies to buildings, to compare towns. A policy is
--   an insured unit (a condominium building can hold many policies; a
--   policy can be contents only; a policy can be commercial) and a building is
--   a structure. A RATIO OVER 100 MEANS MANY POLICIES PER BUILDING (condos,
--   commercial buildings), NOT FULL COVERAGE. Rhode Island, before the
--   threshold: 0 to 404 across the 39 towns (median 32.1; Lincoln, 198
--   policies on 49 buildings, is the 404). With the threshold: 35 towns have a
--   ratio, 9.8 to 125.5, median 33.5, 3 over 100 (Woonsocket, Smithfield,
--   Pawtucket); the 4 without one have 4, 19, 35 and 49 buildings in the zone
--   (West Greenwich, Exeter, Richmond, Lincoln).
--   WHAT IT IS NOT: a take-up rate, the share of buildings or households
--   insured, a coverage rate, or an uninsured rate. The policy's zone is the
--   zone it was rated in, not today's map, and the town split uses tract
--   weights, not addresses.
--
-- WHY NO UNINSURED COUNT (design, verbatim): the table gives no count of
--   uninsured buildings, people or value, and no "buildings net of policies".
--   The difference between buildings in the zone and policies is not a count
--   of unprotected buildings: a policy covers a unit, not a building (a
--   condominium building has many), a building remapped into the 100-year zone
--   can hold a policy rated outside it, and policies split across a tract are
--   estimates. People and value cannot be fixed either: spreading them over
--   the building gap would assume that an uncovered building is an average
--   one, and structure value is concentrated in a few buildings (Providence:
--   about $6.3M per building in the 100-year zone, against $0.5M in
--   Barrington). The exposure columns sit beside the ratio instead.
--
-- CLAIMS (from transform 62; dollars are nominal, as paid, not adjusted for
--   inflation, so years are not comparable). since_year is the year of
--   first_date (2010), so the "since" window follows the policy series.
--   claims_all, paid_all      all years (1978 to 2026): claims (weighted, so
--                             fractional) and total paid. "Flood insurance
--                             claims, all years" and "Paid, all years"
--   claims_since, paid_since  the same from since_year. "... since 2010"
--   top_year, top_year_paid   the year with the largest paid_total, and the
--                             dollars paid in it (the earliest year wins a
--                             tie). "Largest year of paid claims"
--   paid_since_per_building   paid_since / buildings_all: dollars paid since
--                             since_year per building in the town (all
--                             buildings, not only those in a flood zone);
--                             NULL when the town has no buildings and on the
--                             county rows. "Paid since 2010, per building"
--   Caveats: one event can dominate a town (Warwick: 2010 is 67% of all
--   dollars paid); claims count every filed claim, including the 28% that
--   paid nothing (transform 62 has paid_claims for that); the all-years total
--   can be much larger than the since total (Providence).
--
-- NOT-ASSIGNED ROWS (design, verbatim): the county rows (unit_type
--   'county_unassigned', unit_id the county FIPS, unit_kind 'unassigned', the
--   names from transforms 62 and 63) carry only the policy and claims measures,
--   from the same rows of those transforms: the terms and claims that could be
--   placed in a county but not in a town. Exposure and the ratio are NULL on
--   them, not 0, because every building has a town; geometry is NULL because
--   a county's not-assigned share has no shape. policies_change_pct is NULL on
--   them too: what is not assigned shrinks as old tract codes disappear (for
--   example Providence county's 21 first-date policies on older tract codes
--   are gone, which would read -100%), so a percentage change says nothing
--   about the county. policies_change (the difference) is kept, so the sums
--   still reconcile. A measure with nothing on a
--   county row is 0. So: the sum over ALL rows of policies_ref equals the policies
--   in force on the reference date in transform 63 (placed plus not
--   assigned), policies_first likewise on the first date, and claims_all and
--   paid_all equal transform 62's totals. The towns alone are short of those
--   totals by exactly the county rows. The terms dropped for no county, and
--   those in a county outside the AOI, are in no row; they are counted in
--   transforms 62 and 63.
--
-- GEOMETRY: the unit polygon from lake.reporting_units, in the stored CRS,
--   NULL on the county rows.
--
-- ORDERED SUMS: every float sum is sum(x ORDER BY ...) in a fixed order, so a
--   rerun gives the same last digits (a parallel float sum has no fixed order).
--
-- UNIT COLUMNS: unit_type, unit_id, unit_name, unit_kind, county_fips, as in
--   transforms 61 to 63.
--
-- WHAT IT HELD AT DESIGN TIME (Rhode Island, 2026-12-24): 44 rows, 39 towns and
--   5 county rows; reference date 2026-09-30, first date 2010-12-31, since_year
--   2010. Totals over all rows equal transforms 61, 62 and 63: 18,951
--   buildings in the 100-year zone and 15,418 in the additional 500-year band
--   (34,369 in the 500-year total), $22.11B of structure value in the 500-year
--   total, 87,688 people at night in it; 11,322 policies in force on the
--   reference date (7,742 rated in the 100-year zone) and 15,592 on the first
--   date; 6,971 claims and $139,214,922.96 paid, 3,634 claims and
--   $104,249,984.92 since 2010. The county rows hold 132 of the first-date
--   policies and 165 claims ($2,943,448.08), and no reference-date policies.
--   Totals and shares (towns only): buildings_all sums to 397,288 (every
--   building of lake.buildings), people_all to 1,121,269 and value_all to
--   $170,989,953,804, each equal to transform 61 over all bands; the nine
--   shares equal an independent recomputation from 61, 500-year share of
--   buildings runs from 0.1% to 54.0% (Barrington). policies_change_pct is NULL
--   for the 10 towns with under 50 policies on the first date (Hopkinton 1,
--   Foster 6, West Greenwich 8, Central Falls 15, Exeter 22, Scituate 27,
--   Glocester 29 and three more), and runs from -67% to +31% for the other 29.
CREATE OR REPLACE TABLE lake.unit_flood_summary AS
WITH dts AS (
  SELECT min(as_of_date) AS first_date,
         max(as_of_date) FILTER (WHERE is_reference) AS ref_date
  FROM lake.unit_nfip_policies
),
expo AS (
  SELECT unit_type, unit_id,
         coalesce(sum(buildings ORDER BY flood_band) FILTER (WHERE flood_band = 'SFHA'), 0) AS buildings_100,
         coalesce(sum(buildings ORDER BY flood_band) FILTER (WHERE flood_band = '0.2 PCT'), 0) AS buildings_add500,
         coalesce(sum(res_buildings ORDER BY flood_band) FILTER (WHERE flood_band = 'SFHA'), 0) AS res_buildings_100,
         coalesce(sum(res_buildings ORDER BY flood_band) FILTER (WHERE flood_band = '0.2 PCT'), 0) AS res_buildings_add500,
         coalesce(sum(val_struct ORDER BY flood_band) FILTER (WHERE flood_band = 'SFHA'), 0) AS value_100,
         coalesce(sum(val_struct ORDER BY flood_band) FILTER (WHERE flood_band = '0.2 PCT'), 0) AS value_add500,
         coalesce(sum(pop_night_u65 + pop_night_o65 ORDER BY flood_band) FILTER (WHERE flood_band = 'SFHA'), 0) AS people_100,
         coalesce(sum(pop_night_u65 + pop_night_o65 ORDER BY flood_band) FILTER (WHERE flood_band = '0.2 PCT'), 0) AS people_add500,
         coalesce(sum(pop_night_o65 ORDER BY flood_band) FILTER (WHERE flood_band = 'SFHA'), 0) AS people_o65_100,
         coalesce(sum(pop_night_o65 ORDER BY flood_band) FILTER (WHERE flood_band = '0.2 PCT'), 0) AS people_o65_add500,
         coalesce(sum(buildings ORDER BY flood_band), 0) AS buildings_all,
         coalesce(sum(pop_night_u65 + pop_night_o65 ORDER BY flood_band), 0) AS people_all,
         coalesce(sum(val_struct ORDER BY flood_band), 0) AS value_all
  FROM lake.unit_flood_exposure
  GROUP BY unit_type, unit_id
),
pol AS (
  SELECT unit_type, unit_id,
         sum(policies ORDER BY as_of_date) FILTER (WHERE as_of_date = (SELECT ref_date FROM dts)) AS policies_ref,
         sum(policies_sfha ORDER BY as_of_date) FILTER (WHERE as_of_date = (SELECT ref_date FROM dts)) AS policies_sfha_ref,
         sum(policies ORDER BY as_of_date) FILTER (WHERE as_of_date = (SELECT first_date FROM dts)) AS policies_first
  FROM lake.unit_nfip_policies
  GROUP BY unit_type, unit_id
),
clm AS (
  SELECT unit_type, unit_id,
         sum(claims ORDER BY year_of_loss) AS claims_all,
         sum(paid_total ORDER BY year_of_loss) AS paid_all,
         sum(claims ORDER BY year_of_loss) FILTER (WHERE year_of_loss >= year((SELECT first_date FROM dts))) AS claims_since,
         sum(paid_total ORDER BY year_of_loss) FILTER (WHERE year_of_loss >= year((SELECT first_date FROM dts))) AS paid_since
  FROM lake.unit_nfip_claims
  GROUP BY unit_type, unit_id
),
top AS (
  SELECT unit_type, unit_id, year_of_loss AS top_year, paid_total AS top_year_paid
  FROM lake.unit_nfip_claims
  QUALIFY row_number() OVER (PARTITION BY unit_type, unit_id ORDER BY paid_total DESC, year_of_loss) = 1
),
towns AS (
  SELECT u.unit_type, u.unit_id, u.unit_name, u.unit_kind, u.county_fips, u.geometry
  FROM lake.reporting_units u
  WHERE (u.unit_type, u.unit_id) IN (SELECT unit_type, unit_id FROM lake.unit_flood_exposure)
),
counties AS (
  SELECT unit_type, unit_id, min(unit_name) AS unit_name, min(unit_kind) AS unit_kind,
         min(county_fips) AS county_fips, NULL::GEOMETRY AS geometry
  FROM (SELECT unit_type, unit_id, unit_name, unit_kind, county_fips FROM lake.unit_nfip_claims
        UNION ALL
        SELECT unit_type, unit_id, unit_name, unit_kind, county_fips FROM lake.unit_nfip_policies)
  WHERE unit_type = 'county_unassigned'
  GROUP BY unit_type, unit_id
),
units AS (
  SELECT * FROM towns
  UNION ALL
  SELECT * FROM counties
)
SELECT u.unit_type, u.unit_id, u.unit_name, u.unit_kind, u.county_fips,
       e.buildings_100, e.buildings_add500, e.buildings_100 + e.buildings_add500 AS buildings_500,
       e.res_buildings_100, e.res_buildings_add500, e.res_buildings_100 + e.res_buildings_add500 AS res_buildings_500,
       e.value_100, e.value_add500, e.value_100 + e.value_add500 AS value_500,
       e.people_100, e.people_add500, e.people_100 + e.people_add500 AS people_500,
       e.people_o65_100, e.people_o65_add500, e.people_o65_100 + e.people_o65_add500 AS people_o65_500,
       e.buildings_all, e.people_all, e.value_all,
       100 * e.buildings_100 / nullif(e.buildings_all, 0) AS buildings_100_share,
       100 * e.buildings_add500 / nullif(e.buildings_all, 0) AS buildings_add500_share,
       100 * (e.buildings_100 + e.buildings_add500) / nullif(e.buildings_all, 0) AS buildings_500_share,
       100 * e.people_100 / nullif(e.people_all, 0) AS people_100_share,
       100 * e.people_add500 / nullif(e.people_all, 0) AS people_add500_share,
       100 * (e.people_100 + e.people_add500) / nullif(e.people_all, 0) AS people_500_share,
       100 * e.value_100 / nullif(e.value_all, 0) AS value_100_share,
       100 * e.value_add500 / nullif(e.value_all, 0) AS value_add500_share,
       100 * (e.value_100 + e.value_add500) / nullif(e.value_all, 0) AS value_500_share,
       (SELECT ref_date FROM dts) AS ref_date,
       (SELECT first_date FROM dts) AS first_date,
       year((SELECT first_date FROM dts)) AS since_year,
       coalesce(p.policies_ref, 0) AS policies_ref,
       coalesce(p.policies_sfha_ref, 0) AS policies_sfha_ref,
       coalesce(p.policies_first, 0) AS policies_first,
       coalesce(p.policies_ref, 0) - coalesce(p.policies_first, 0) AS policies_change,
       CASE WHEN u.unit_type <> 'county_unassigned' AND coalesce(p.policies_first, 0) >= 50
            THEN 100 * (coalesce(p.policies_ref, 0) - p.policies_first) / p.policies_first END AS policies_change_pct,
       CASE WHEN e.buildings_100 >= 50
            THEN 100 * coalesce(p.policies_sfha_ref, 0) / e.buildings_100 END AS policies_per_100_buildings_100,
       coalesce(c.claims_all, 0) AS claims_all,
       coalesce(c.paid_all, 0) AS paid_all,
       coalesce(c.claims_since, 0) AS claims_since,
       coalesce(c.paid_since, 0) AS paid_since,
       CASE WHEN e.buildings_all > 0 THEN coalesce(c.paid_since, 0) / e.buildings_all END AS paid_since_per_building,
       t.top_year, t.top_year_paid,
       u.geometry
FROM units u
LEFT JOIN expo e USING (unit_type, unit_id)
LEFT JOIN pol p USING (unit_type, unit_id)
LEFT JOIN clm c USING (unit_type, unit_id)
LEFT JOIN top t USING (unit_type, unit_id)
ORDER BY u.unit_type, u.unit_id;
