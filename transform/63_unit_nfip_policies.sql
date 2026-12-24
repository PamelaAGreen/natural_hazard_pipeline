-- transform/63_unit_nfip_policies.sql
-- WHAT: one row per reporting unit and date (grain key: unit_type, unit_id,
--   as_of_date), only where there are policies in force. as_of_date is each
--   31 December from the first full year of the data, plus one reference
--   date (is_reference true on that date's rows, false on the others).
--
-- PURPOSE: NFIP policies in force by municipality over time: how many
--   policies, how much building and contents coverage, how much premium, and
--   how many policies inside and outside the Special Flood Hazard Area
--   (SFHA), in each reporting unit on each date.
--
-- SOURCE: lake.silver_nfip_policies (OpenFEMA NfipPolicies v3, redacted).
--   One row is one policy TERM, not one policy; policyCount weights the row
--   (1 on most rows, up to 199 on 1,937 of 211,862 for Rhode Island, for
--   example a condominium). Fields used: id, policyEffectiveDate,
--   policyTerminationDate, cancellationDateOfFloodPolicy, policyCount,
--   censusGeoid, ratedFloodZone, totalBuildingInsuranceCoverage,
--   totalContentsInsuranceCoverage, totalInsurancePremiumOfThePolicy.
--
-- IN FORCE (design, verbatim): a term is in force on a date when
--   policyEffectiveDate is on or before the date, policyTerminationDate is
--   after the date, AND the term is not cancelled by the date, that is, it
--   has no cancellationDateOfFloodPolicy, or that date is after the date.
--   Policies in force are the sum of policyCount over those terms. A term
--   cancelled on or before the date is excluded even if its termination date
--   is later. Dates are compared as dates (the time of day is dropped).
--   Rhode Island, 2026-09-30: 11,720 policies meet the first two tests; 389 of
--   them were cancelled by then, so 11,331 are in force.
--
-- REFERENCE DATE (design, verbatim): computed from the data, never typed. It
--   is the last month-end on or before the latest policyEffectiveDate in the
--   table: that date itself when it is a month-end, otherwise the last day of
--   the month before. FEMA's policy file runs about 40 days behind (asOfDate
--   2026-11-10; latest effective date 2026-09-30), and every term effective
--   after the cut is missing, so in-force counts after the latest effective
--   date fall away (Rhode Island: 11,720 on 2026-09-30, 10,646 on 2026-10-31
--   and 9,765 on 2026-11-30, the last two incomplete). A month-end avoids a
--   half-loaded month. The reference date moves forward by itself when FEMA
--   refreshes the file. Today it is 2026-09-30.
--
-- WHY THE SERIES STARTS IN 2010, AND THE LONG-TERM CAVEAT (design,
--   verbatim): the data starts with terms effective 2009-01-01 (no term ends
--   before 2010-01-01), so a count in 2009 misses terms written in 2008 and
--   still in force: Rhode Island had 30 policies in force on 2009-01-01 and
--   11,897 on 2009-09-30, against about 15,500 at the end of 2009. The first
--   date with a full year of earlier terms behind it is 31 December of the
--   year after the first effective year: the series starts there (the first
--   effective year plus one: 2010). It is computed from the data, not typed.
--   Caveat: almost all terms last 365 or 366 days, but 184 terms (183
--   policies) last longer, up to 1,095 days, 172 of them effective in 2010.
--   A long term written in 2008 would still be in force in 2010 or 2011 and is
--   missing, so counts on the 2010 and 2011 dates may be low by up to about
--   1% (an estimate from the 2010 long terms, not measured). Counts are
--   complete from 2012 on.
--   The year-end dates also stop at the last 31 December on or before the
--   reference date; the reference date is added on top.
--
-- PLACING (design, verbatim): the same as transform 62. The county is the
--   first 5 digits of censusGeoid. Policies have no county field, so a term
--   with no censusGeoid cannot be placed in a county at all: it is DROPPED
--   (counted in the checks). Only terms in the AOI counties
--   (lake.silver_tiger_counties) are kept; a term in another county is
--   dropped. The tract is the first 11 digits of censusGeoid, and each term is
--   split across that tract's units by lake.tract_unit_weights (transform 60):
--   every measure is multiplied by the unit's weight, so policies can be
--   fractional. A term whose tract is not in the weights (older tract codes)
--   goes to its county's not-assigned row: unit_type 'county_unassigned',
--   unit_id the county FIPS, unit_name "<county name>, not assigned to a
--   town", unit_kind 'unassigned'. These are never spread across towns.
--   Placed plus not assigned plus dropped equals the policies in force on each
--   date, straight from silver.
--
-- MEASURES per row:
--   policies               policyCount, weighted
--   policies_sfha          the policies whose ratedFloodZone begins with A or
--                          V (SFHA: A, AE, AH, AO, AR, A99, A01 to A30, AOB,
--                          AHB; V, VE, V01 to V30), weighted
--   policies_outside_sfha  the policies in zones X, B, C and D (D is a zone
--                          not yet studied, counted as outside), weighted
--   policies_zone_blank    the policies whose ratedFloodZone is blank, which
--                          are in neither group, weighted. policies =
--                          policies_sfha + policies_outside_sfha +
--                          policies_zone_blank.
--   building_coverage      totalBuildingInsuranceCoverage, weighted
--   contents_coverage      totalContentsInsuranceCoverage, weighted
--   premium                totalInsurancePremiumOfThePolicy, weighted
--   Coverage and premium are TOTALS FOR THE ROW (the term), not per policy:
--   on rows with policyCount above 1 the building coverage grows with the
--   count (average 470,000 at 2 policies, 935,000 at 5, 2,065,000 at 10, and
--   222,000 at 1). So they are summed as they are and never multiplied by
--   policyCount. The premium is the whole term's premium, in dollars as
--   written, not adjusted for inflation. Two terms have a negative premium
--   (a refund): they are kept.
--
-- UNIT COLUMNS: the same as transforms 61 and 62 (unit_type, unit_id,
--   unit_name, unit_kind, county_fips), from lake.reporting_units (transform
--   59), where the unit_kind mapping lives.
--
-- ORDERED SUMS: every float sum is sum(x ORDER BY id), so a rerun gives the
--   same last digits (a parallel float sum has no fixed order).
--
-- QUALITY OF THE POLICIES (Rhode Island, 2026-12-24, 211,862 terms, 247,536
--   policies): ratedFloodZone is never null, but 176 terms (0.08%) have it
--   blank, 172 of them effective in 2010 (1 in 2011, 3 in 2013). All 176 are
--   long terms (over 366 days): they are 176 of the 184 long terms. Being
--   long, they stay in force for years, so blank-zone policies show on the
--   2010 to 2012 dates (172, 173 and 173 policies) and 3 on each of the 2013
--   to 2015 dates, and on no later date. censusGeoid is null on 658
--   terms (0.3%), falling from about 60 a year in 2009 to 2010 to none from
--   2025: these are dropped. 1,442 terms (0.7%) have a block group whose tract
--   is not in the weights (about 150 a year in 2010 to 2012, 3 in 2024, 2 in
--   2025, none in 2026), likely older tract codes: they are not assigned. 32
--   terms are in a county outside the AOI (a block group in another state): they
--   are dropped. Latitude and longitude are not used.
--
-- WHAT IT HELD AT DESIGN TIME (Rhode Island, 2026-12-24): 705 rows, 17 dates
--   (31 December 2010 to 2025, and the reference date 2026-09-30), 39 towns plus
--   the county not-assigned rows. On 2010-12-31, 15,654 policies in force: 15,460
--   placed in towns, 132 not assigned, 62 dropped (60 with no censusGeoid, 2
--   in a county outside the AOI). On 2026-09-30, 11,331: 11,322 placed, 0 not
--   assigned, 9 dropped (8 and 1). On every date, placed plus not assigned plus
--   dropped equals the in-force total straight from silver. At the reference
--   date, 7,742 of the 11,322 placed policies (68.4%) are in the SFHA, 3,580
--   outside, none blank.
--
-- Reads lake tables only. Nothing is measured in space, so no measure_crs.
CREATE OR REPLACE TABLE lake.unit_nfip_policies AS
WITH ref AS (
  SELECT CASE WHEN mx = last_day(mx) THEN mx
              ELSE (date_trunc('month', mx)::DATE - 1) END AS ref_date,
         year(mn) + 1 AS first_year
  FROM (SELECT max(policyEffectiveDate)::DATE AS mx,
               min(policyEffectiveDate)::DATE AS mn
        FROM lake.silver_nfip_policies)
),
dates AS (
  SELECT make_date(y::INTEGER, 12, 31) AS as_of_date
  FROM ref, range(ref.first_year, year(ref.ref_date) + 1) r(y)
  WHERE make_date(y::INTEGER, 12, 31) <= ref.ref_date
  UNION
  SELECT ref_date FROM ref
),
terms AS (
  SELECT id,
         policyEffectiveDate::DATE AS eff,
         policyTerminationDate::DATE AS term_end,
         cancellationDateOfFloodPolicy::DATE AS cancelled,
         policyCount AS n,
         left(censusGeoid, 5) AS county_fips,
         left(censusGeoid, 11) AS tract_geoid,
         CASE WHEN trim(coalesce(ratedFloodZone, '')) = '' THEN 'blank'
              WHEN regexp_matches(upper(trim(ratedFloodZone)), '^[AV]') THEN 'sfha'
              ELSE 'outside' END AS zone_group,
         totalBuildingInsuranceCoverage::DOUBLE AS building_coverage,
         totalContentsInsuranceCoverage::DOUBLE AS contents_coverage,
         totalInsurancePremiumOfThePolicy::DOUBLE AS premium
  FROM lake.silver_nfip_policies
  WHERE censusGeoid IS NOT NULL
    AND left(censusGeoid, 5) IN (SELECT GEOID FROM lake.silver_tiger_counties)
),
in_force AS (
  SELECT t.*, d.as_of_date
  FROM terms t
  JOIN dates d ON t.eff <= d.as_of_date
              AND t.term_end > d.as_of_date
              AND (t.cancelled IS NULL OR t.cancelled > d.as_of_date)
),
placed AS (
  SELECT f.*, w.unit_type, w.unit_id, w.weight
  FROM in_force f
  JOIN lake.tract_unit_weights w ON w.tract_geoid = f.tract_geoid
),
not_placed AS (
  SELECT f.*
  FROM in_force f
  WHERE NOT EXISTS (SELECT 1 FROM lake.tract_unit_weights w WHERE w.tract_geoid = f.tract_geoid)
),
by_unit AS (
  SELECT u.unit_type, u.unit_id, u.unit_name, u.unit_kind, u.county_fips,
         p.as_of_date,
         p.as_of_date = (SELECT ref_date FROM ref) AS is_reference,
         sum(p.n * p.weight ORDER BY p.id) AS policies,
         sum(CASE WHEN p.zone_group = 'sfha' THEN p.n * p.weight ELSE 0 END ORDER BY p.id) AS policies_sfha,
         sum(CASE WHEN p.zone_group = 'outside' THEN p.n * p.weight ELSE 0 END ORDER BY p.id) AS policies_outside_sfha,
         sum(CASE WHEN p.zone_group = 'blank' THEN p.n * p.weight ELSE 0 END ORDER BY p.id) AS policies_zone_blank,
         sum(p.building_coverage * p.weight ORDER BY p.id) AS building_coverage,
         sum(p.contents_coverage * p.weight ORDER BY p.id) AS contents_coverage,
         sum(p.premium * p.weight ORDER BY p.id) AS premium
  FROM placed p
  JOIN lake.reporting_units u ON u.unit_type = p.unit_type AND u.unit_id = p.unit_id
  GROUP BY u.unit_type, u.unit_id, u.unit_name, u.unit_kind, u.county_fips, p.as_of_date
),
by_county AS (
  SELECT 'county_unassigned' AS unit_type,
         n.county_fips AS unit_id,
         k.NAME || ', not assigned to a town' AS unit_name,
         'unassigned' AS unit_kind,
         n.county_fips,
         n.as_of_date,
         n.as_of_date = (SELECT ref_date FROM ref) AS is_reference,
         sum(n.n::DOUBLE ORDER BY n.id) AS policies,
         sum(CASE WHEN n.zone_group = 'sfha' THEN n.n::DOUBLE ELSE 0 END ORDER BY n.id) AS policies_sfha,
         sum(CASE WHEN n.zone_group = 'outside' THEN n.n::DOUBLE ELSE 0 END ORDER BY n.id) AS policies_outside_sfha,
         sum(CASE WHEN n.zone_group = 'blank' THEN n.n::DOUBLE ELSE 0 END ORDER BY n.id) AS policies_zone_blank,
         sum(n.building_coverage ORDER BY n.id) AS building_coverage,
         sum(n.contents_coverage ORDER BY n.id) AS contents_coverage,
         sum(n.premium ORDER BY n.id) AS premium
  FROM not_placed n
  JOIN lake.silver_tiger_counties k ON k.GEOID = n.county_fips
  GROUP BY n.county_fips, k.NAME, n.as_of_date
)
SELECT * FROM by_unit
UNION ALL
SELECT * FROM by_county
ORDER BY unit_type, unit_id, as_of_date;
