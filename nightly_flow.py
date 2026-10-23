from prefect import flow, task
from prefect.schedules import Cron
import subprocess, sys

@task(retries=2, retry_delay_seconds=120, task_run_name="{step_name}")
def run(step_name: str, cmd: str):
    print(f"--- {step_name} ---")
    subprocess.run(cmd, shell=True, check=True)   # check=True: loud failures

@flow(log_prints=True)
def nightly():
    run("ingest",       "./ingest.sh")
    run("optimize",     "./optimize.sh")
    run("refresh lake", "./refresh_lake.sh")

if __name__ == "__main__":
    if "--once" in sys.argv:
        nightly()                                  # manual test run
    else:
        # 1:00 AM local (America/New_York, this Mac's zone); without a
        # timezone Prefect would run it at 1:00 UTC = 9 PM EDT / 8 PM EST
        nightly.serve(name="nightly",
                      schedule=Cron("0 1 * * *", timezone="America/New_York"))
