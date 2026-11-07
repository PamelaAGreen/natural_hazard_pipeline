from prefect import flow, task
from prefect.schedules import Cron
import subprocess, sys

@task(retries=2, retry_delay_seconds=120, task_run_name="{step_name}")
def run(step_name: str, cmd: str):
    print(f"--- {step_name} ---")
    # Stream the script's stdout and stderr into the Prefect run log, line by line
    proc = subprocess.Popen(cmd, shell=True, stdout=subprocess.PIPE,
                            stderr=subprocess.STDOUT, text=True)
    for line in proc.stdout:
        print(line.rstrip("\n"))
    if proc.wait() != 0:                           # loud failures
        raise subprocess.CalledProcessError(proc.returncode, cmd)

@flow(name="nightly-ri", log_prints=True)
def nightly_ri():
    run("ingest",       "./ingest.sh")
    run("optimize",     "./optimize.sh")
    # a broken promise is not a network hiccup: no retries
    run.with_options(retries=0)("contract gate", "./checks.sh")
    run("refresh lake", "./refresh_lake.sh")
    run("transform",    "./transform.sh")

if __name__ == "__main__":
    if "--once" in sys.argv:
        nightly_ri()                               # manual test run
    else:
        # 2:00 AM local (America/New_York, this Mac's zone); without a
        # timezone Prefect would run it at 2:00 UTC = 10 PM EDT / 9 PM EST
        nightly_ri.serve(name="nightly-ri",
                         schedule=Cron("0 2 * * *", timezone="America/New_York"))
