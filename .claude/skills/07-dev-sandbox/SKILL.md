---
name: 07-dev-sandbox
description: Test a transform against dev tables before it touches the real ones - write to a dev_ prefix, compare, promote or throw away. Use when the user says "try this safely," "dev version," "test the transform first," or is changing a transform that downstream things already read. The lightest possible dev/prod separation.
---

Source: Matt Forrest, SpatialLab pipelines roadmap (https://forrest.nyc/go/spatial-lab/).

# Dev Sandbox

Dev/prod separation without a second environment: the sandbox is a
naming convention plus discipline. A changed transform writes to
`dev_{table}` first, gets compared against the real table, and is
promoted only when the diff is understood. Nothing goes straight to
prod — even here, even solo.

## Steps

1. Copy the transform being changed, point its output at the dev name:
   `CREATE OR REPLACE TABLE lake.dev_parcels_master AS ...`
   Everything else identical. Run it.
2. Compare dev against prod, and make the diff EXPLAINABLE, not just
   visible:
   ```sql
   SELECT
     (SELECT count(*) FROM lake.parcels_master)      AS prod_rows,
     (SELECT count(*) FROM lake.dev_parcels_master)  AS dev_rows;
   -- plus: columns added/removed (DESCRIBE both), and a spot-check of
   -- rows that changed, with the reason the change intends
   ```
3. The user reads the diff and says one of two words:
   - "promote": the real transform file gets the change, runs once,
     and the dev table is dropped
   - "discard": drop the dev table, the file never changes
4. Either way: `DROP TABLE lake.dev_parcels_master;` — sandboxes are
   disposable BY DEFINITION. A dev table older than a day is litter;
   if any dev_* tables exist at the start of this skill, list them and
   ask before anything else.

## Why this counts as dev/prod

- The real guarantee was never the second server — it's that nothing
  downstream reads your experiment until a human compared it to
  reality and said promote
- At team scale this same idea gets machinery (dbt targets, SQLMesh
  virtual environments, a staging warehouse). The discipline you're
  building is the part that transfers; the machinery is a rental.

## This skill never

- Lets a transform write to a real table on its first run after a change
- Promotes without the explained diff and the explicit word
- Leaves dev_* tables behind
