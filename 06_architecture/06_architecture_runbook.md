# 06 — Architecture: Runbook

The prompts I ran, in order. See `README.md` in this folder for the
verdict and what was deferred, and `docs/architecture.mmd` and
`docs/architecture-decisions.md` for the results. The kit's numbering is
kept; Prompts 3 to 5 were not run (see `README.md`).

Rhythm: paste one prompt at a time, and answer the interview from what
actually exists in the repo.

## Setup (once)

- Skills `06-draw-the-architecture` and `06-defend-the-architecture`.
  They are not in this repo's `.claude/skills/` yet, so add them before
  running Prompts 0 to 2.
- Steps 01–05 work, so there is a real system to draw.

---

## Prompt 0 — Prime

```
Read skills/06-draw-the-architecture.md. Answer in five lines: the
three workloads and their physics, the five zones left to right, and
what this skill is forbidden from doing. Do not run anything.
```

**Adaptation:** the skill isn't at `skills/`; it's
`.claude/skills/06-draw-the-architecture/SKILL.md`, and the agent found
it. **Should happen:** the three workloads, the five zones, and "it never
proposes a design."

## Prompt 1 — Draw the system I already built

```
/06-draw-the-architecture

Interview me about the Rhode Island pipeline from steps 01-05. I'll
answer from what actually exists in this repo.
```

**Should happen:** one question at a time, in order: sources, workloads,
the lake, engines, delivery, the tier. My answers are in
`docs/architecture-decisions.md`. The ones that shaped the diagram:

- **Sources:** all eight external and public; I produce none.
- **Workloads:** all analytical. Transactional none, serving none.
- **Lake:** real paths and the eight `lake.silver_*` tables; gold none.
- **Engines:** each with its reason, including that the engines came from
  the course.
- **Delivery:** only me, running ad hoc queries in the DuckDB UI.
- **The tier:** it stops at the lake.

Then the agent wrote `docs/architecture.mmd` and
`docs/architecture-decisions.md`. Two follow-ups:

```
Two fixes: draw optimize and refresh as steps inside the Lake
(bronze → silver → catalog), with only the downloads in Ingest and
Prefect shown running the whole nightly build. Then render the
Mermaid and confirm it parses.
```

The agent had no Mermaid renderer and I told it not to install one, so I
checked the render myself in an online renderer. Then three layout
fixes:

```
Three layout fixes:
1. Serving between the Lake and Delivery, using an invisible link (~~~)
   from the catalog.
2. One path only: silver → contract gate → catalog, with the refresh
   label on the gate → catalog arrow; remove the direct silver →
   catalog arrow.
3. Label the Prefect lines "runs ingest", "runs optimize", "runs gate"
   and "runs refresh".
Change nothing else.
```

The agent also added `SV ~~~ D1`, which I hadn't asked for; without it
Delivery sits in the same column as Serving.

## Prompt 2 — Defend it

```
/06-defend-the-architecture

Question the Rhode Island pipeline diagram. Go hard.
```

**Should happen:** 7 to 10 questions on my own diagram, one at a time,
and a verdict (held, wobbled, named risks). I got nine, on: the failed
night, a silent schema change, Prefect against cron, 10x scale, why
there is no gold, overlapping runs, provenance for a model, the cheapest
box, and DuckLake's reasons.

If it starts suggesting fixes, say "name the risk, don't fix it." That
didn't happen here.

Then the named risks went into the log:

```
Add the five named risks to docs/architecture-decisions.md in my words,
under a "Named risks (accepted)" heading with today's date. Change
nothing else.
```

## Prompt 7 — Commit

```
Stage and commit docs/: architecture.mmd and architecture-decisions.md.
Message: "Architecture: diagram, decision log and named risks". Plan
first, then push.
```

**Adaptations:** two files, not three diagrams and three logs, and a push
(the kit says no push). The agent's push failed because its shell has no
GitHub credentials; the commit reached the remote with a later push from
my own terminal.

## Cold-test rehearsal (a note)

Prompt 6 in the kit has no agent and no notes. On paper or a whiteboard,
ten minutes, out loud: five zones for a system I know, every engine
traced to a workload, and an answer ready for "why?" on every box. A
box that can't survive "why?" isn't mine yet. Nothing from it is saved in
the repo.
