# 06 — Architecture

Draw the Rhode Island pipeline as it runs today, then defend every box
out loud. No code: the output is a diagram, a decision log and a list of
risks accepted on purpose. Builds on the architecture kit from
[Matt Forrest's SpatialLab (Modern GIS)](https://forrest.nyc/go/spatial-lab/).

## The idea

Two agent skills with the roles inverted: you make every decision, the
agent never proposes a design.

| Skill | The agent is | It does | It never |
|---|---|---|---|
| `06-draw-the-architecture` | the scribe | interviews you zone by zone, then renders your answers | suggests a box, fills a zone you left empty, classifies a workload for you |
| `06-defend-the-architecture` | the sparring partner | asks 7 to 10 hard questions, one at a time, then gives a verdict | redesigns, or edits the diagram |

The diagram has five zones, left to right: Sources → Ingest → Lake →
Serving → Delivery. Each workload is classed as transactional (touch one
record safely), analytical (scan millions) or serving (the same answer,
thousands of times).

## What's in here

```
06_architecture/
├── README.md                    ← this overview, the verdict, what's deferred
└── 06_architecture_runbook.md   ← the prompts, in order
```

Produced by this step (elsewhere in the repo):

- [`docs/architecture.mmd`](../docs/architecture.mmd): the Mermaid
  diagram of the system as it runs today.
  - [`DuckLake Geospatial Data Pipeline ... .pdf`](../docs/DuckLake Geospatial Data Pipeline-2026-11-05-155812.pdf): the Mermaid
  diagram of the system as it runs today.
- [`docs/architecture-decisions.md`](../docs/architecture-decisions.md):
  the decision log, with my reasons verbatim, and the named risks.
- `.claude/skills/06-draw-the-architecture/` and
  `06-defend-the-architecture/`: the two agent skills.

## What came out of it

- One diagram and one decision log, for the Rhode Island system from
  steps 01 to 05.
- Three zones drawn empty on purpose: transactional workloads (nobody
  edits records), serving (no web map or API) and gold (no pre-built
  answers yet).
- Five risks accepted on the record (below).
- Since step 08 the gold zone holds two derived tables (`structures_master`,
  `huc12_summary`); see [`08_spatial_joins/`](../08_spatial_joins/). The
  bullets and verdict here record the session as it was.
- Update 2026-12-23: step 10 added a static web map on GitHub Pages and
  two more gold tables (`buildings`, `aoi_outline`), so serving is built and
  gold holds five tables; see [`10_web_map/`](../10_web_map/).
- Update 2026-12-24: the map's areas are now towns, fed by four more gold
  tables (`unit_flood_exposure`, `unit_nfip_claims`, `unit_nfip_policies`,
  `unit_flood_summary`); see [`10_web_map/`](../10_web_map/).

## The defend verdict

Nine questions on my own diagram. The risks are in the decision log under
"Named risks (accepted)"; held and wobbled come from the session.

**Held**
- A failed night: the gate stops the run before the refresh, so the lake
  keeps the last good snapshot.
- Prefect over cron: I can say what would make me swap and what cron
  would lose (retries, run history, the gate as its own task).
- Where the system stops: four concrete triggers for building gold.
- DuckLake: kept as cheap insurance against a bad load, after I dropped
  the reason that depended on gold and serving.

**Wobbled**
- Run time at 10x: "could run for hours" has no measured number behind
  it. Time a full cold rebuild of the biggest layer.
- DuckLake's second reason leaned on gold and serving being built, which
  conflicts with the tier. Resolved under the probe.

**Named risks** ([full wording](../docs/architecture-decisions.md))
1. No alerts, so a skipped morning check means silent staleness.
2. A column not in `required_columns` can change and pass the gate.
3. At 10x the disk fills first, and a big release could run for hours.
4. Overlapping manual and nightly runs share unlocked silver and temp
   files.
5. After 30 days the inputs behind a result can't be reproduced.

## Decisions

**Draw what runs today.** The empty zones stay empty; an empty zone is
information.

**Optimize and refresh are steps inside the Lake,** drawn as the arrows
bronze → silver and gate → catalog. Only the downloads are in Ingest.
Prefect runs the whole nightly build, drawn as dotted "runs" lines,
because Mermaid can't draw one box around several zones.

**One path to the catalog:** silver → contract gate → catalog, with the
refresh label on the last arrow.

**The Mermaid was checked by hand** in an online renderer. The agent had
no renderer, and nothing was installed for it.

## Not done here

- **Target-state diagram and its defence** (the kit's Prompts 4 and 5):
  to revisit once the gold layers are built, when there's something to
  move toward.
- **Current state of an org system** (the kit's Prompt 3): skipped. There
  is no current org system to draw.
- **The five named risks are accepted, not fixed.** Provenance after 30
  days is the one to settle before a model depends on the lake.
