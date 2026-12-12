"""Create one unique isolated smoke room and seat for browser verification."""
import argparse
import json
import os
from pathlib import Path
import secrets
import sys


def config(repo: Path) -> dict[str, str]:
    values: dict[str, str] = {}
    for line in (repo / ".env.local").read_text(encoding="utf-8").splitlines():
        key, separator, value = line.partition("=")
        if separator and not key.lstrip().startswith("#"):
            values[key.strip()] = value
    return values


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("--repo-root", default=os.getcwd())
    args = parser.parse_args()
    repo = Path(args.repo_root).resolve()
    cfg = config(repo)
    os.environ["CAMPUS_WEB_PORT"] = "18171"
    os.environ["CAMPUS_DEMO_PASSWORD"] = cfg["CAMPUS_DEMO_PASSWORD"]
    sys.path.insert(0, str(repo / "scripts"))
    from smoke import BrowserSession  # noqa: E402

    admin = BrowserSession()
    admin.login("sysadmin")
    suffix = secrets.token_hex(4).upper()
    room = f"VERIFY-M3-{suffix}"
    created = admin.call(
        "/api/manage/rooms",
        body={
            "id": room,
            "name": room,
            "building": "阶段2B-2浏览器验收楼",
            "floor": 6,
            "roomNumber": room,
            "department": "CS",
            "openHour": 8,
            "closeHour": 22,
            "weekdays": list(range(1, 8)),
            "enabled": True,
        },
        status=201,
    )
    seat = admin.call(
        f"/api/manage/rooms/{room}/seats",
        body={"label": "A01", "outlet": "NONE", "enabled": True},
        status=201,
    )
    print(json.dumps({"roomId": created["id"], "seatId": seat["id"]}, ensure_ascii=False))


if __name__ == "__main__":
    main()
