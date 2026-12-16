from prefect import flow, task
from prefect.schedules import Cron
import subprocess, sys

PARTIAL = 3                                        # ingest.sh: ran, but some layers failed

@task(retries=2, retry_delay_seconds=120, task_run_name="{step_name}")
def run(step_name: str, cmd: str, partial_ok: bool = False):
    print(f"--- {step_name} ---")
    # Stream the script's stdout and stderr into the Prefect run log, line by line
    proc = subprocess.Popen(cmd, shell=True, stdout=subprocess.PIPE,
                            stderr=subprocess.STDOUT, text=True)
    partial = None
    for line in proc.stdout:
        print(line.rstrip("\n"))
        if line.startswith("INGEST PARTIAL:"):
            partial = line.strip()
    rc = proc.wait()
    if rc == PARTIAL and partial_ok and partial:   # the one exit that is not a crash
        return partial
    if rc != 0:                                    # loud failures
        raise subprocess.CalledProcessError(rc, cmd)

@flow(name="nightly-ri", log_prints=True)
def nightly_ri():
    # ingest retries failed layers itself (25 min apart), so no task retries;
    # a partial ingest lets the rest of the night run, then flags the run
    degraded = run.with_options(retries=0)("ingest", "./ingest.sh", partial_ok=True)
    run("optimize",     "./optimize.sh")
    # a broken promise is not a network hiccup: no retries
    run.with_options(retries=0)("contract gate", "./checks.sh")
    run("refresh lake", "./refresh_lake.sh")
    run("transform",    "./transform.sh")
    if degraded:                                   # every task ran; the run is still not green
        raise RuntimeError(f"DEGRADED: {degraded}")

if __name__ == "__main__":
    if "--once" in sys.argv:
        nightly_ri()                               # manual test run
    else:
        # 2:00 AM local (America/New_York, this Mac's zone); without a
        # timezone Prefect would run it at 2:00 UTC = 10 PM EDT / 9 PM EST
        nightly_ri.serve(name="nightly-ri",
                         schedule=Cron("0 2 * * *", timezone="America/New_York"))
