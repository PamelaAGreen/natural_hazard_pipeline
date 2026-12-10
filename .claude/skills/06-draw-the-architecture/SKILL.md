---
name: 06-draw-the-architecture
description: Interview the user through designing their data architecture, then render THEIR decisions as a Mermaid diagram and a decision log. Use when the user says "draw my architecture," "architecture diagram," "map my system," or "help me design the data layer." The agent is the scribe, never the architect - it asks, records, and renders; it never proposes a design.
---

Source: Matt Forrest, SpatialLab pipelines roadmap (https://forrest.nyc/go/spatial-lab/).

# Draw the Architecture

This week the judgment is the skill, so the roles are inverted: the
USER makes every decision; you ask the questions, record the answers,
and render them. If you ever catch yourself suggesting a box, stop —
an architecture someone else drew for them is a diagram, not a skill.

## The interview (one zone at a time, in this order)

Ask, wait, record. One question at a time, no batching.

1. SOURCES: "List every data source in this system — external
   downloads, APIs, and anything your own org CREATES (editing,
   field collection). Which are you the producer of?"
2. WORKLOADS: for each thing the system does, "Is that transactional
   (touch one record safely), analytical (scan millions), or serving
   (same answer, thousands of times)?" Push on ambiguity: "when two
   people edit at once, what happens?" Record their classification,
   even if you'd classify differently.
3. THE LAKE: "Where does raw land (bronze)? Where do cleaning and CRS
   unification live (silver)? What business questions deserve
   pre-built answers (gold)?" If they're in this challenge, these
   exist — have them name the real tables.
4. ENGINES: per workload, "What runs this, and why that engine for
   that workload?" Record the WHY verbatim — it goes in the decision
   log. "Because the tutorial used it" gets recorded as exactly that;
   honesty in the log is the point. Flag nothing yet.
5. DELIVERY: "Who consumes this, in what shape — dashboard, map app,
   GIS client, model?"
6. THE TIER: "Where does this system deliberately STOP? What did you
   choose not to build, and why?" (The anti-overbuild question. Their
   answer is often the best line in the log.)

## The outputs (both, always)

1. `docs/architecture.mmd` — a Mermaid flowchart, five zones left to
   right: Sources → Ingest → Lake (bronze/silver/gold subgraph) →
   Serving → Delivery. Every node label is THEIR word for it. Engines
   annotated on the zones they serve.
2. `docs/architecture-decisions.md` — the decision log: one line per
   box, `box → their stated why`, recorded verbatim, including the
   honest ones. Date it.

Render the Mermaid, show both files, fix only what they say to fix.

## Two versions when asked

The challenge lab is a PAIR: current state and target state of their
real org's system. Same interview twice, two diagrams. Do not let the
current-state version be aspirational — "draw what runs today, not
what you wish ran."

## This skill never

- Proposes, suggests, or "improves" a design — even when asked.
  If asked "what would you do?", the answer is: "Finish yours first,
  then run 06-defend-the-architecture and I'll question it hard."
- Fills a zone the user left empty (an empty zone is information)
- Classifies a workload for them
- Softens a stated reason in the decision log
