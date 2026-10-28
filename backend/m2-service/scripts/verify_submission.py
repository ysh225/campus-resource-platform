"""Create one explicitly labelled development application and verify its idempotent receipt.

Uses only M2 HTTP. Run from repository root with --credentials-file .env.
This writes ONE development application per successful run; it does not approve/cancel it.
Never use a production base URL. No passwords or bearer tokens are printed.
"""
import argparse
from datetime import datetime, timedelta
import json
import os
import uuid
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
                    k, v = line.rstrip("\n").split("=", 1)
                    if k.startswith("M2_SEED_") and k.endswith("_PASSWORD"):
                        credentials[k] = v
    credentials.update({k: v for k, v in os.environ.items() if k.startswith("M2_SEED_")})
    opener = urllib.request.build_opener(urllib.request.ProxyHandler({}))

    def call(method, path, payload=None, token=None, key=None, expected=200):
        headers = {"Content-Type": "application/json"}
        if token:
            headers["Authorization"] = "Bearer " + token
        if key:
            headers["Idempotency-Key"] = key
        request = urllib.request.Request(args.base_url.rstrip("/") + path, method=method, headers=headers,
                                         data=json.dumps(payload).encode() if payload is not None else None)
        try:
            response = opener.open(request, timeout=8)
        except urllib.error.HTTPError as error:
            response = error
        with response:
            assert response.status == expected, f"{path}: expected {expected}, received {response.status}"
            result = json.load(response)
            if expected in (200, 201):
                assert result["code"] == "OK"
            return result, response.headers.get("Idempotency-Replayed")

    def login(kind):
        password = credentials.get("M2_SEED_" + kind.upper() + "_PASSWORD")
        if not password:
            raise SystemExit("Missing developer password for " + kind)
        result, _ = call("POST", "/api/m2/auth/login", {"username": "m2-" + kind, "password": password})
        return result["data"]["token"]

    applicant, viewer = login("applicant"), login("viewer")
    try:
        flow, _ = call("GET", "/api/m2/rooms/m2-room-campus-101/approval-flow", token=applicant)
        assert len(flow["data"]["steps"]) == 2
        tomorrow = (datetime.now(ZoneInfo("Asia/Shanghai")) + timedelta(days=1)).replace(hour=9, minute=0, second=0, microsecond=0)
        payload = {"roomId": "m2-room-campus-101", "startTime": tomorrow.isoformat(),
                   "endTime": (tomorrow + timedelta(hours=1)).isoformat(), "attendeeCount": 10,
                   "purpose": "[M2开发验证] 提交流程与幂等回执检查"}
        key = "m2-verify-" + uuid.uuid4().hex
        first, replayed = call("POST", "/api/m2/applications", payload, applicant, key, 201)
        assert replayed == "false"
        receipt = first["data"]
        assert receipt["status"] == "PENDING_APPROVAL" and receipt["currentStep"] == 1
        assert len(receipt["openingWindows"]) == 7
        assert [s["status"] for s in receipt["stages"]] == ["PENDING", "WAITING"]
        assert datetime.fromisoformat(receipt["approvalDeadline"]) < datetime.fromisoformat(receipt["startTime"])
        second, replayed = call("POST", "/api/m2/applications", payload, applicant, key)
        assert replayed == "true" and first == second
        error, _ = call("POST", "/api/m2/applications", {**payload, "purpose": "不同用途"}, applicant, key, 409)
        assert error["code"] == "IDEMPOTENCY_KEY_REUSED"
        call("POST", "/api/m2/applications", payload, viewer, key, 403)
        print("PASS: workflow preview, persisted submission, stage snapshot, deadlines, idempotent replay and permission checks; applicationId=" + receipt["applicationId"])
    finally:
        call("POST", "/api/m2/auth/logout", token=applicant)
        call("POST", "/api/m2/auth/logout", token=viewer)


if __name__ == "__main__":
    main()
