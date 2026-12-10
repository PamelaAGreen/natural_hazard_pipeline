---
name: 04-stand-up-prefect
description: One-time Prefect setup - install it, start the local server, confirm the UI, and point the profile at it. Use when the user says "install prefect," "stand up prefect," "set up the prefect server," or when 04-schedule-with-prefect finds no working Prefect. Environment only; writes no flows.
---

Source: Matt Forrest, SpatialLab pipelines roadmap (https://forrest.nyc/go/spatial-lab/).

# Stand Up Prefect

One-time environment setup so the scheduling skill has something to
schedule into. Three pieces: the package, the server, and the profile
that connects them. No flows get written here.

## Steps

1. Check what exists first:
   ```bash
   prefect version 2>/dev/null || echo "not installed"
   ```
   Already installed and working? Say so and skip to step 4. Never
   reinstall over a working setup.

2. Install (show the command, user approves; match how the repo manages
   Python — uv if there's a pyproject, pip otherwise):
   ```bash
   uv add prefect        # or: pip install -U prefect
   prefect version       # expect 3.x
   ```

3. Point the profile at the local server (one time, survives restarts):
   ```bash
   prefect config set PREFECT_API_URL="http://127.0.0.1:4200/api"
   ```

4. Start the server — the user runs this one, in its own terminal,
   because it stays in the foreground and belongs to them:
   ```bash
   prefect server start
   ```
   Say plainly: this terminal stays open. Closing it stops the UI and
   the API. (Backgrounding and always-on setups are a later graduation;
   a visible terminal is the honest version for learning.)

5. Verify (below), report, stop.

## Verify block

```bash
prefect version
prefect config view | grep PREFECT_API_URL
curl -s http://127.0.0.1:4200/api/health
```

Then open http://localhost:4200 in a browser: the dashboard loads,
empty of runs. Report all four results. An empty dashboard is the
correct end state — 04-schedule-with-prefect fills it.

## The mental model (one line in the report)

The server is the STATE primitive standing on its own: it remembers
runs even when nothing is running. Cron never had this piece; that's
most of what just got stood up.

## Troubleshooting the two common failures

- Port 4200 already in use: something else (or an old server) is
  there. `lsof -i :4200` to see it; never kill a process without
  showing the user what it is first.
- UI loads but flows later can't connect: the profile points somewhere
  else. `prefect config view` and re-run step 3.

## This skill never

- Writes or modifies flow files (that's 04-schedule-with-prefect)
- Sets up Prefect Cloud, auth, work pools, or Docker
- Backgrounds the server with nohup/launchd — visible is the point
- Kills existing processes without showing the user what they are
