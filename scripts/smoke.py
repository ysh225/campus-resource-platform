"""Exercise one booking in a disposable local stack with the demo clock on an opening hour."""
import http.cookiejar
import json
import os
from urllib.error import HTTPError
from urllib.parse import urlencode
from urllib.request import build_opener, HTTPCookieProcessor, Request

base = "http://127.0.0.1:" + os.environ.get("CAMPUS_WEB_PORT", "18170")
password = os.environ["CAMPUS_DEMO_PASSWORD"]


class BrowserSession:
    def __init__(self):
        self.client = build_opener(HTTPCookieProcessor(http.cookiejar.CookieJar()))
        self.csrf_headers = {}

    def call(self, path, *, body=None, form=False, status=200, method=None):
        headers = {}
        data = None
        if body is not None or method in {"PUT", "PATCH", "DELETE"}:
            headers.update(self.csrf_headers)
        if body is not None:
            headers["Content-Type"] = "application/x-www-form-urlencoded" if form else "application/json"
            data = (urlencode(body) if form else json.dumps(body)).encode()
        try:
            response = self.client.open(Request(base + path, data=data, headers=headers, method=method), timeout=10)
        except HTTPError as error:
            response = error
        with response:
            payload = response.read()
            if response.status != status:
                raise AssertionError(f"{path} expected {status}, got {response.status}: {payload[:300]!r}")
            return json.loads(payload) if payload else None

    def refresh_token(self):
        csrf = self.call("/api/csrf")
        self.csrf_headers = {csrf["headerName"]: csrf["token"]}

    def login(self, username):
        self.refresh_token()
        self.call("/api/login", body={"username": username, "password": password}, form=True)
        self.refresh_token()
        assert self.call("/api/me")["username"] == username


def main():
    student, admin = BrowserSession(), BrowserSession()
    assert student.call("/health")["status"] == "UP"
    student.call("/api/me", status=401)
    student.login("student1")
    admin.login("admin")
    clock = student.call("/api/rooms/time")
    if not clock["fixed"] or not clock["canBookCurrentHour"]:
        raise RuntimeError("Run on disposable data with CAMPUS_DEMO_INSTANT=2026-12-07T01:00:00Z")
    slot = {"date": clock["date"], "startHour": clock["hour"], "endHour": clock["hour"] + 1}
    seats = student.call("/api/seats?" + urlencode({**slot, "roomId": "library", "outlet": "FIXED"}))
    assert seats and all(seat["outlet"] == "FIXED" for seat in seats)
    chosen = seats[0]
    order = student.call("/api/reservations", body={**slot, "seatId": chosen["id"]}, status=201)
    display = "/api/rooms/library/check-in-code"
    student.call(display, status=403)
    code = admin.call(display)["code"]
    done = student.call("/api/reservations/" + str(order["id"]) + "/check-in", body={"code": code})
    assert done["status"] == "CHECKED_IN"
    history = student.call("/api/reservations")
    assert any(item["id"] == order["id"] and item["status"] == "CHECKED_IN" for item in history)
    print("PASS login, scoped code display, plug filter, reservation, check-in and persisted history")


if __name__ == "__main__":
    main()
