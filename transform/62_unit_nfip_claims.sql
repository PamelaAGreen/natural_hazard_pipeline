-- transform/62_unit_nfip_claims.sql
-- WHAT: one row per reporting unit and year of loss (grain key: unit_type,
--   unit_id, year_of_loss), only where there are claims. A unit-year with no
--   claims has no row.
--
-- PURPOSE: NFIP flood insurance claims by municipality and year: how many
--   claims, and how many dollars paid, in each reporting unit in each year.
--
-- SOURCE: lake.silver_nfip_claims (OpenFEMA NfipClaims v3, redacted, one row
--   per claim, key id). Fields used: id, yearOfLoss, censusGeoid (block group,
--   12 digits), countyCode (5 digits), amountPaidOnBuildingClaim,
--   amountPaidOnContentsClaim, amountPaidOnIncreasedCostOfComplianceClaim.
--
-- COUNTY (design, verbatim): the first 5 digits of censusGeoid, or countyCode
--   when censusGeoid is null. Only claims in the AOI counties
--   (lake.silver_tiger_counties, which config 06 fills from configs/_aoi.yaml)
--   are kept. A claim with no county at all, and a claim whose county is not
--   an AOI county, are dropped (they are counted in the checks, below).
--   censusGeoid comes first, so a claim whose censusGeoid and countyCode
--   disagree goes by its censusGeoid.
--
-- HOW CLAIMS ARE PLACED (design, verbatim): block group to tract to town. The
--   tract is the first 11 digits of censusGeoid (the block group's 12 digits
--   begin with its tract). Each claim is split across that tract's units by
--   lake.tract_unit_weights (transform 60), so a claim's count and dollars
--   are multiplied by each unit's weight. The weights of one tract add up to
--   1, so nothing is gained or lost in the split. The weights are by
--   structures (the share of the tract's structures in each unit), so a claim
--   is spread where the tract's buildings are. Placing a block group by the
--   tract is a limit: a block group is smaller than a tract, but the weights
--   exist only per tract.
--
-- NOT ASSIGNED (design, verbatim): a claim in an AOI county with no
--   censusGeoid, or whose tract is not in the weights (older tract codes,
--   from before the 2020 tracts), is not placed in any town. It goes to one
--   row per county and year with unit_type 'county_unassigned', unit_id the
--   county FIPS and unit_name "<county name>, not assigned to a town". These
--   are never spread across towns. unit_kind is 'unassigned' and county_fips
--   is the county.
--
-- MEASURES per row:
--   claims                claims, weighted by the tract weights, so they can
--                         be fractional; a whole number only in the
--                         'county_unassigned' rows. Every filed claim counts,
--                         including those that paid nothing.
--   paid_claims           the claims with more than $0 paid in total (the
--                         three amounts added), weighted the same way, so
--                         paid_claims <= claims. claims minus paid_claims is
--                         the claims that paid nothing.
--   paid_building         amountPaidOnBuildingClaim, weighted
--   paid_contents         amountPaidOnContentsClaim, weighted
--   paid_icc              amountPaidOnIncreasedCostOfComplianceClaim, weighted
--   paid_total            the three amounts added, weighted
--   A null amount counts as 0 in the sums.
--   DOLLARS ARE NOMINAL: as paid in the year of the claim, not adjusted for
--   inflation. Do not compare years, or add them, as if they were in the
--   same year's dollars.
--
-- UNIT COLUMNS: the same as transform 61 (unit_type, unit_id, unit_name,
--   unit_kind, county_fips), from lake.reporting_units (transform 59), where
--   the unit_kind mapping lives.
--
-- ORDERED SUMS: every float sum is sum(x ORDER BY id), so a rerun gives the
--   same last digits (a parallel float sum has no fixed order).
--
-- QUALITY OF THE CLAIMS (from the facts step, config 19, Rhode Island,
--   2026-12-24, 7,038 claims): censusGeoid is null on 165 (2.3%, mostly before
--   2000); countyCode is null on 66, and one geoid (a New Hampshire block
--   group) disagrees with its countyCode; 6,806 of the 6,873 non-null geoids
--   (99.0%) match the 2020 tracts in the lake, and the rest are likely older
--   tract vintages. Latitude and longitude are rounded to 0.1 degree, so a
--   claim cannot be placed from them, and the table is not geocoded.
--   1,968 of the 7,038 claims (28%) have a total paid of 0 or null (1,882 have
--   null on all three amounts); they count in claims, not in paid_claims, and
--   add no dollars.
--   yearOfLoss is never null and always equals the year of dateOfLoss.
--
-- WHAT IT HELD AT DESIGN TIME (Rhode Island, 2026-12-24, 7,038 claims,
--   $139,623,011.64 paid): 65 claims ($408,088.68) dropped for no county at
--   all; 2 claims ($0) dropped for a county outside the AOI (42 and 33);
--   6,971 AOI claims ($139,214,922.96) kept. Of those, 6,806 claims
--   ($136,271,474.88) are placed in towns and 165 ($2,943,448.08) are not
--   assigned: 100 ($1,132,200.61) with no censusGeoid, 65 ($1,811,247.47)
--   whose tract is not in the weights. 898 rows, 39 towns with claims, years
--   1978 to 2026, one 'county_unassigned' row per county and year with
--   claims. Placed plus not assigned equals the AOI claims in silver.
-- Reads lake tables only. Nothing is measured in space, so no measure_crs.
CREATE OR REPLACE TABLE lake.unit_nfip_claims AS
WITH c AS (
  SELECT id,
         yearOfLoss AS year_of_loss,
         coalesce(left(censusGeoid, 5), countyCode) AS county_fips,
         left(censusGeoid, 11) AS tract_geoid,
         coalesce(amountPaidOnBuildingClaim, 0) AS paid_building,
         coalesce(amountPaidOnContentsClaim, 0) AS paid_contents,
         coalesce(amountPaidOnIncreasedCostOfComplianceClaim, 0) AS paid_icc
  FROM lake.silver_nfip_claims
),
aoi AS (
  SELECT * FROM c
  WHERE county_fips IN (SELECT GEOID FROM lake.silver_tiger_counties)
),
placed AS (
  SELECT a.id, a.year_of_loss, a.paid_building, a.paid_contents, a.paid_icc,
         w.unit_type, w.unit_id, w.weight
  FROM aoi a
  JOIN lake.tract_unit_weights w ON w.tract_geoid = a.tract_geoid
),
not_placed AS (
  SELECT a.*
  FROM aoi a
  WHERE NOT EXISTS (SELECT 1 FROM lake.tract_unit_weights w WHERE w.tract_geoid = a.tract_geoid)
),
by_unit AS (
  SELECT u.unit_type, u.unit_id, u.unit_name, u.unit_kind, u.county_fips,
         p.year_of_loss,
         sum(p.weight ORDER BY p.id) AS claims,
         sum(CASE WHEN p.paid_building + p.paid_contents + p.paid_icc > 0 THEN p.weight ELSE 0 END ORDER BY p.id) AS paid_claims,
         sum(p.paid_building * p.weight ORDER BY p.id) AS paid_building,
         sum(p.paid_contents * p.weight ORDER BY p.id) AS paid_contents,
         sum(p.paid_icc * p.weight ORDER BY p.id) AS paid_icc,
         sum((p.paid_building + p.paid_contents + p.paid_icc) * p.weight ORDER BY p.id) AS paid_total
  FROM placed p
  JOIN lake.reporting_units u ON u.unit_type = p.unit_type AND u.unit_id = p.unit_id
  GROUP BY u.unit_type, u.unit_id, u.unit_name, u.unit_kind, u.county_fips, p.year_of_loss
),
by_county AS (
  SELECT 'county_unassigned' AS unit_type,
         n.county_fips AS unit_id,
         k.NAME || ', not assigned to a town' AS unit_name,
         'unassigned' AS unit_kind,
         n.county_fips,
         n.year_of_loss,
         count(*)::DOUBLE AS claims,
         count(*) FILTER (WHERE n.paid_building + n.paid_contents + n.paid_icc > 0)::DOUBLE AS paid_claims,
         sum(n.paid_building ORDER BY n.id) AS paid_building,
         sum(n.paid_contents ORDER BY n.id) AS paid_contents,
         sum(n.paid_icc ORDER BY n.id) AS paid_icc,
         sum(n.paid_building + n.paid_contents + n.paid_icc ORDER BY n.id) AS paid_total
  FROM not_placed n
  JOIN lake.silver_tiger_counties k ON k.GEOID = n.county_fips
  GROUP BY n.county_fips, k.NAME, n.year_of_loss
)
SELECT * FROM by_unit
UNION ALL
SELECT * FROM by_county
ORDER BY unit_type, unit_id, year_of_loss;
