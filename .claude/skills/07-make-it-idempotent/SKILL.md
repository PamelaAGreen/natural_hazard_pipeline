---
name: 07-make-it-idempotent
description: Audit every step of the nightly run for idempotency and prove it with the double-run test - run everything twice, demand identical state. Use when the user says "make it idempotent," "audit the pipeline," "is this safe to re-run," or "double-run test." Classifies steps, fixes only the unsafe ones, proves the result with checksums.
---

Source: Matt Forrest, SpatialLab pipelines roadmap (https://forrest.nyc/go/spatial-lab/).

# Make It Idempotent

Idempotent: run it twice, get the same state. No dupes, no drift. This
is the property that makes retries, reruns, and backfills safe — and
it's testable with one literal test: run everything twice and compare.

## Steps

1. Audit first, change nothing. For each step in run_nightly.sh,
   classify it out loud:
   - REPLACE steps (write a whole file, CREATE OR REPLACE a table):
     idempotent by construction. Most of this pipeline already is —
     that was a design choice made for you in weeks 1-3. Name it.
   - APPEND steps (add rows to something that keeps rows): the danger
     zone. Running twice doubles data. Today that's any incremental
     pull (the inspections CDC pattern, when it arrives) and anything
     a learner added on their own.
2. Report the audit as a table: step | class | safe to re-run | why.
3. For each unsafe step, propose the smallest fix and wait for approval:
   - Keyed overwrite: append becomes "insert only rows whose key isn't
     already there" (anti-join on the natural key), or
   - High-water mark: only pull rows past the stored maximum, so a
     rerun pulls nothing new
   Never fix a replace step that isn't broken, and never bolt state
   files onto something CREATE OR REPLACE already solves.
4. Run the proof. Report, stop.

## The double-run proof (the whole point)

```bash
./run_nightly.sh
duckdb -c "SELECT 'run1' AS run, table_name, count(*) FROM ... " > /tmp/run1.txt
# counts per lake table + file checksums for silver:
shasum data/silver/*.parquet >> /tmp/run1.txt

./run_nightly.sh
# same queries > /tmp/run2.txt

diff /tmp/run1.txt /tmp/run2.txt && echo "IDEMPOTENT" || echo "DRIFT FOUND"
```

Note on checksums: identical row contents can produce differing file
bytes (write timestamps in metadata). Counts and column checksums
(`SELECT sum(hash(acct)) FROM ...`) are the honest comparison; say
which you used. DRIFT FOUND is a finding to show the user, never to
quietly fix.

## This skill never

- Changes a step without classifying it first and getting approval
- Adds try/except, sleeps, or lock files (those treat symptoms)
- Declares idempotency without the double-run proof actually run
