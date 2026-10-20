from prefect import flow, task
from prefect.schedules import Cron
import os, subprocess, sys

@task(retries=2, retry_delay_seconds=120)
def run(step_name: str, cmd: str):
    print(f"--- {step_name} ---")
    subprocess.run(cmd, shell=True, check=True)   # check=True: loud failures

@task(retries=0)   # a network hiccup deserves a retry; a broken promise does not
def gate(step_name: str, cmd: str):
    print(f"--- {step_name} ---")
    subprocess.run(cmd, shell=True, check=True)

@flow(log_prints=True)
def nightly():
    run("ingest",       "./ingest.sh")
    run("optimize",     "./optimize.sh")
    gate("contract gate", "./checks.sh")
    run("refresh lake", "./refresh_lake.sh")

if __name__ == "__main__":
    os.chdir(os.path.dirname(os.path.abspath(__file__)))   # scripts use repo-relative paths
    if "--once" in sys.argv:
        nightly()                                  # manual test run
    else:
        # 1 AM America/New_York (EDT/EST), not UTC
        nightly.serve(name="nightly", schedule=Cron("0 1 * * *", timezone="America/New_York"))
