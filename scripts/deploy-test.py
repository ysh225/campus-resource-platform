"""Deploy the full suite to a shared test host with Docker Compose v2."""
import argparse
from datetime import datetime, timezone
import fcntl
import json
from pathlib import Path
import subprocess
import time


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--env-file", type=Path, required=True, help="Host-specific test environment file")
    parser.add_argument("--revision", required=True, help="Commit or release tree being deployed")
    args = parser.parse_args()
    env_file = args.env_file.resolve(strict=True)
    project = Path(__file__).resolve().parents[1]
    compose = ["docker", "compose", "--env-file", str(env_file), "-p", "campus-shared-test"]
    # Keep the lock across startup and verification. Concurrent deployments wait here.
    with (env_file.parent / "deployment.lock").open("a") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        subprocess.run(compose + ["up", "-d", "--build", "--remove-orphans", "--wait", "--wait-timeout", "180"],
                       cwd=project, check=True)
        probe = compose + ["exec", "-T", "web", "wget", "-qO-", "http://127.0.0.1/health"]
        deadline = time.monotonic() + 90
        while True:
            result = subprocess.run(probe, cwd=project, capture_output=True, timeout=12)
            if result.returncode == 0 and json.loads(result.stdout).get("status") == "UP":
                break
            if time.monotonic() >= deadline:
                raise RuntimeError("The test gateway did not become ready after deployment")
            time.sleep(2)
        record = {"revision": args.revision, "verified_utc": datetime.now(timezone.utc).isoformat()}
        pending = env_file.parent / "deployment.pending"
        pending.write_text(json.dumps(record, indent=2) + "\n")
        pending.replace(env_file.parent / "deployment.json")


if __name__ == "__main__":
    main()
