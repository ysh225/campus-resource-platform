"""Validate an owned M3 E2E fixture through the running Vite proxy."""
import json
import os
from pathlib import Path
import sys


def main() -> None:
    manifest_path = Path(os.environ["CAMPUS_FIXTURE_MANIFEST"]).resolve(strict=True)
    manifest = json.loads(manifest_path.read_text(encoding="utf-8"))
    target = manifest.get("targetDatabase") or {}
    if (
        manifest.get("schemaVersion") != 1
        or manifest.get("owner") != "verify-campus-resource-platform-fixture"
        or manifest.get("lifecycle") != "READY"
        or target.get("host") != "127.0.0.1"
        or target.get("port") != 5432
        or target.get("databaseName") != "campus_smoke"
    ):
        raise AssertionError("untrusted fixture manifest")

    os.environ["CAMPUS_WEB_PORT"] = "5176"
    repo = Path(__file__).resolve().parents[4]
    sys.path.insert(0, str(repo / "scripts"))
    from smoke import BrowserSession  # noqa: E402

    password = os.environ["CAMPUS_DEMO_PASSWORD"]
    sessions = {}
    try:
        for account in manifest["accounts"]:
            session = BrowserSession()
            session.login(account["username"])
            current = session.call("/api/me")
            if (
                current["username"] != account["username"]
                or current["role"] != account["accountRole"]
                or sorted(current["permissions"]) != sorted(account["permissions"])
            ):
                raise AssertionError("fixture account identity or permissions mismatch")
            sessions[account["role"]] = session

        admin = sessions["admin"]
        catalog = admin.call("/api/access/catalog")
        expected_users = {account["username"] for account in manifest["accounts"]}
        catalog_users = {account["username"] for account in catalog["accounts"]}
        if not expected_users.issubset(catalog_users):
            raise AssertionError("fixture accounts are not visible through access catalog")
        grants = {grant["username"] for grant in catalog["grants"]}
        expected_grant_users = {
            account["username"]
            for account in manifest["accounts"]
            if account["accountRole"] == "STAFF"
        }
        if not expected_grant_users.issubset(grants):
            raise AssertionError("fixture grants are not visible through access catalog")
        rooms = {room["id"] for room in catalog["rooms"]}
        if manifest["room"]["id"] not in rooms:
            raise AssertionError("fixture room is not visible through access catalog")

        for role in ("reporterA", "reporterB"):
            rooms = sessions[role].call("/api/repairs/rooms")
            room = next((item for item in rooms if item["id"] == manifest["room"]["id"]), None)
            if room is None:
                raise AssertionError("fixture room is not available to a reporter")
            if room["building"] != manifest["room"]["building"]:
                raise AssertionError("fixture room address mismatch")

        sessions["dispatcher"].call("/api/repairs")
        sessions["technicianA"].call("/api/repairs")
        sessions["technicianB"].call("/api/repairs")
        print(
            json.dumps(
                {
                    "httpValid": True,
                    "runId": manifest["runId"],
                    "roomId": manifest["room"]["id"],
                    "logins": len(sessions),
                    "passwordPresent": bool(password),
                },
                separators=(",", ":"),
            )
        )
    finally:
        for session in sessions.values():
            try:
                session.refresh_token()
                session.call("/api/logout", body={}, method="POST", status=204)
            except Exception:
                pass


if __name__ == "__main__":
    main()
