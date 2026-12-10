---
name: 08-stand-up-postgis
description: One-time setup of the transactional side - PostGIS in Docker, seeded with a synthetic building-inspections table, so config 09's CDC pipeline has a source. Use when the user says "stand up postgis," "set up the OLTP," "seed the inspections," or when config 09 fails for lack of a database. Environment only; mirrors 04-stand-up-prefect.
---

Source: Matt Forrest, SpatialLab pipelines roadmap (https://forrest.nyc/go/spatial-lab/).

# Stand Up PostGIS

The architecture from week 6 has a transactional zone; today it gets
real. PostGIS here plays the role it's genuinely great at: an
operational database where records get edited — NOT an analytics
warehouse. This is the "GIS is the source system" story from week 1,
finally embodied.

## Steps

1. Check what exists: `docker ps` (is a postgres already running?),
   `docker compose version`. Never stand up a second database next to
   a working one — if port 5432 is taken, show the user what owns it.
2. Write infra/docker-compose.yml (below), show it, start it —
   `docker compose up -d` — and wait for healthy.
3. Seed the inspections table (below). ~50k synthetic rows keyed to
   REAL parcel accts sampled from the lake, with an updated_at column
   — that column is the whole point: it's config 09's high-water mark.
4. Verify, report, stop.

## infra/docker-compose.yml

```yaml
services:
  postgis:
    image: postgis/postgis:16-3.4
    environment:
      POSTGRES_DB: groundwork
      POSTGRES_USER: gis
      POSTGRES_PASSWORD: localdev   # local only; never a real secret
    ports: ["5432:5432"]
    volumes: ["pgdata:/var/lib/postgresql/data"]
volumes:
  pgdata:
```

## The seed (DuckDB does it — no Python needed)

```bash
duckdb -c "
INSTALL postgres; LOAD postgres;
ATTACH 'dbname=groundwork host=localhost user=gis password=localdev' AS pg (TYPE postgres);
CREATE TABLE pg.building_inspections AS
SELECT
  row_number() OVER ()                              AS inspection_id,
  acct,
  ['electrical','plumbing','structural','fire'][1 + (random()*3)::INT] AS inspection_type,
  ['pass','fail','follow-up'][1 + (random()*2)::INT]                   AS result,
  (DATE '2024-01-01' + (random()*700)::INT)          AS inspected_on,
  now() - (random()*700)::INT * INTERVAL 1 day       AS updated_at
FROM (SELECT acct FROM read_parquet('data/silver/silver_hcad_parcels.parquet')
      USING SAMPLE 50000);
"
```

Synthetic on purpose, real keys on purpose: fake facts about real
parcels join cleanly downstream without inventing geography.

## Verify block

```bash
docker compose -f infra/docker-compose.yml ps
duckdb -c "INSTALL postgres; LOAD postgres;
ATTACH 'dbname=groundwork host=localhost user=gis password=localdev' AS pg (TYPE postgres, READ_ONLY);
SELECT count(*), min(updated_at), max(updated_at) FROM pg.building_inspections;"
```

Report: container healthy, ~50k rows, updated_at range. Then say the
mental model line: this database will be EDITED (week 10's drill);
everything else we've built gets REPLACED. Different physics, now
physically different systems.

## This skill never

- Puts a real password anywhere (localdev is fine BECAUSE it's local)
- Loads analytics tables into PostGIS — the lake is the warehouse;
  this box does editing
- Re-seeds over an existing table without asking (edits may exist)