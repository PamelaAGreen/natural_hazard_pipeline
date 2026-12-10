---
name: 08-the-big-join
description: Join every parcel/building to the flood zones as a transform - correct predicate, left-join discipline, grain check, and an SFHA sanity band. Use when the user says "the big join," "attach flood zones," "hazard enrichment," or "join X to the zones." Pure DuckDB through the week 7 transform convention; the user picks the predicate and defends it.
---

Source: Matt Forrest, SpatialLab pipelines roadmap (https://forrest.nyc/go/spatial-lab/).

# The Big Join

Metro-scale spatial joins are laptop work in 2026 — IF the layout from
week 2 did its job and the join is written with intent. This skill
lands the hazard enrichment as a numbered transform. The user owns two
decisions: the predicate and what happens to non-matches.

## Steps

1. Ask the two decisions, no defaults:
   - Predicate: point-in-polygon via ST_PointOnSurface (one zone per
     parcel, protects the grain — the week 7 pattern) or full
     ST_Intersects (parcels can match multiple zones — grain changes,
     and that's sometimes RIGHT for risk: "touches any floodway").
     They choose and say why; the why goes in the header comments.
   - Non-matches: LEFT JOIN so parcels outside every zone keep their
     row with NULL zone. (If they say inner join, push back once:
     silently dropping dry parcels is the classic wrong answer.)
2. Write transform/20_parcels_hazards.sql in the week 7 shape: design
   comments, CREATE OR REPLACE, reads lake tables only.
3. Run it twice (reflex). Grain check against the chosen predicate's
   expected grain.
4. Run the sanity band. Report and stop.

## The transform shape

```sql
-- transform/20_parcels_hazards.sql
-- WHAT: one row per parcel + its flood zone (grain key: acct)
-- PREDICATE: point-on-surface within zone — [user's reason]
-- NON-MATCHES: LEFT JOIN; dry parcels keep rows, zone NULL
CREATE OR REPLACE TABLE lake.parcels_hazards AS
SELECT
  p.acct,
  z.fld_zone,
  (z.fld_zone IN ('A','AE','AH','AO','VE')) AS sfha_flag
FROM lake.parcels_master p
LEFT JOIN lake.silver_fema_nfhl z
  ON ST_Within(ST_PointOnSurface(p.geometry), z.geometry);
```

(Column names checked against the real NFHL table first — DESCRIBE
before writing, always.)

## The sanity band (report all three)

- Row count == parcels_master count exactly (left-join discipline held)
- SFHA rate between 5% and 45% for Harris County — report the actual
  number; it goes in the user's notes and it's a conversation starter
- Time the run and log it: this is the number that recalibrates
  instincts. Say it plainly: "2.1M parcels × flood zones in N seconds,
  on this laptop."

## This skill never

- Chooses the predicate or quietly converts LEFT to INNER
- Runs against file paths (lake names only — transforms live
  downstream of the lake)
- Reports timing without the machine context (rows, seconds, laptop)