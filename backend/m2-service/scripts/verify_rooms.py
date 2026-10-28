"""Verify M2 room HTTP APIs using explicit local developer fixtures, without other modules.

Run from repository root with: python3 backend/m2-service/scripts/verify_rooms.py --credentials-file .env
The script prints no credentials or bearer tokens and creates no applications.
"""
import argparse
from datetime import datetime, timedelta
import json
import os
from zoneinfo import ZoneInfo
import urllib.error
import urllib.request


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--base-url", default="http://127.0.0.1:8090")
    parser.add_argument("--credentials-file")
    args = parser.parse_args()
    credentials = {}
    if args.credentials_file:
        with open(args.credentials_file, encoding="utf-8") as source:
            for line in source:
                if "=" in line and not line.lstrip().startswith("#"):
                    key, value = line.rstrip("\n").split("=", 1)
                    if key.startswith("M2_SEED_") and key.endswith("_PASSWORD"):
                        credentials[key] = value
    credentials.update({k: v for k, v in os.environ.items() if k.startswith("M2_SEED_")})
    opener = urllib.request.build_opener(urllib.request.ProxyHandler({}))

    def call(method, path, payload=None, token=None, expected=200):
        headers = {"Content-Type": "application/json"}
        if token:
            headers["Authorization"] = "Bearer " + token
        request = urllib.request.Request(args.base_url.rstrip("/") + path, method=method, headers=headers,
                                         data=json.dumps(payload).encode() if payload is not None else None)
        try:
            response = opener.open(request, timeout=8)
        except urllib.error.HTTPError as error:
            response = error
        with response:
            assert response.status == expected, f"{method} {path}: expected {expected}, received {response.status}"
            result = json.load(response)
            if expected == 200:
                assert result["code"] == "OK", path
            return result.get("data")

    def login(kind):
        password = credentials.get("M2_SEED_" + kind.upper() + "_PASSWORD")
        if not password:
            raise SystemExit("Missing local seed password for " + kind)
        return call("POST", "/api/m2/auth/login", {"username": "m2-" + kind, "password": password})["token"]

    call("GET", "/api/m2/rooms", expected=401)
    applicant, viewer = login("applicant"), login("viewer")
    try:
        rooms = call("GET", "/api/m2/rooms?buildingCode=M2-BUILDING-A&size=100", token=applicant)
        assert "m2-room-campus-101" in [r["id"] for r in rooms["items"]]
        assert "m2-room-disabled-301" not in [r["id"] for r in rooms["items"]]
        detail = call("GET", "/api/m2/rooms/m2-room-campus-101", token=applicant)
        assert detail["room"]["capacity"] == 40 and len(detail["openingWindows"]) == 7
        options = call("GET", "/api/m2/application-options", token=applicant)
        assert options["checkScope"] == "LOCAL_ROOM_RULES_ONLY" and not options["checksOtherModules"]
        tomorrow = (datetime.now(ZoneInfo("Asia/Shanghai")) + timedelta(days=1)).replace(hour=9, minute=0, second=0, microsecond=0)
        request = {"startTime": tomorrow.isoformat(), "endTime": (tomorrow + timedelta(hours=1)).isoformat(), "attendeeCount": 10}
        assert call("POST", "/api/m2/rooms/m2-room-campus-101/check-application", request, applicant)["eligible"]
        denied = call("POST", "/api/m2/rooms/m2-room-disabled-301/check-application", request, applicant)
        assert not denied["eligible"] and "ROOM_DISABLED" in [v["code"] for v in denied["violations"]]
        denied = call("POST", "/api/m2/rooms/m2-room-campus-101/check-application", {**request, "attendeeCount": 41}, applicant)
        assert not denied["eligible"] and "CAPACITY_EXCEEDED" in [v["code"] for v in denied["violations"]]
        call("POST", "/api/m2/rooms/m2-room-campus-101/check-application", request, viewer, 403)
        call("GET", "/api/m2/rooms/does-not-exist", token=applicant, expected=404)
        call("GET", "/api/m2/rooms?size=101", token=applicant, expected=400)
    finally:
        call("POST", "/api/m2/auth/logout", token=applicant)
        call("POST", "/api/m2/auth/logout", token=viewer)
    print("PASS: M2 room listing, details, rules, valid/disabled/capacity checks, permissions and argument validation")


if __name__ == "__main__":
    main()
