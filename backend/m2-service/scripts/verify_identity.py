"""Verify actual M2 identity HTTP endpoints without calling other business modules.

From repository root:
  python3 backend/m2-service/scripts/verify_identity.py --credentials-file .env
Passwords can instead be supplied through M2_SEED_*_PASSWORD environment variables.
This script never prints credentials or bearer tokens.
"""
import argparse
import json
import os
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

    def call(method, path, payload=None, token=None, expected=200, extra_headers=None):
        headers = {"Content-Type": "application/json", **(extra_headers or {})}
        if token:
            headers["Authorization"] = "Bearer " + token
        request = urllib.request.Request(args.base_url.rstrip("/") + path, method=method,
                                         headers=headers,
                                         data=json.dumps(payload).encode() if payload is not None else None)
        try:
            response = opener.open(request, timeout=8)
        except urllib.error.HTTPError as error:
            response = error
        with response:
            assert response.status == expected, f"{method} {path}: expected {expected}, received {response.status}"
            result = json.load(response)
            assert result["code"] == ("OK" if expected == 200 else "UNAUTHORIZED"), path
            return result.get("data")

    def login(kind):
        key = "M2_SEED_" + kind.upper() + "_PASSWORD"
        password = credentials.get(key)
        if not password:
            raise SystemExit("Missing local seed password for " + kind + "; use environment or --credentials-file")
        return call("POST", "/api/m2/auth/login", {"username": "m2-" + kind, "password": password})["token"]

    call("GET", "/api/m2/ping")
    call("GET", "/api/m2/auth/me", expected=401, extra_headers={"X-User-Id": "m2-local-approver"})
    call("POST", "/api/m2/auth/login", {"username": "m2-applicant", "password": "incorrect-password"}, expected=401)
    applicant = login("applicant")
    second = login("applicant")
    approver = login("approver")
    viewer = login("viewer")
    me = call("GET", "/api/m2/auth/me?userId=m2-local-approver", token=applicant,
              extra_headers={"X-User-Id": "m2-local-approver"})
    assert me["userId"] == "m2-local-applicant", "client-supplied identity was trusted"
    assert "password" not in me and "passwordHash" not in me
    assert call("GET", "/api/m2/eligibility", token=applicant)["eligibleToApply"] is True
    approval = call("GET", "/api/m2/eligibility", token=approver)
    assert approval["canApprove"] is True and approval["approvalDepartmentIds"] == ["dept-software"]
    assert call("GET", "/api/m2/eligibility", token=viewer)["eligibleToApply"] is False
    call("POST", "/api/m2/auth/logout", token=applicant)
    call("GET", "/api/m2/auth/me", token=applicant, expected=401)
    call("GET", "/api/m2/auth/me", token=second)
    for token in (second, approver, viewer):
        call("POST", "/api/m2/auth/logout", token=token)
    print("PASS: standalone M2 login, trusted identity, eligibility, approval scope, logout and session isolation")


if __name__ == "__main__":
    main()
