"""Exercise overlapping repairs, room approvals and seat bookings through the HTTP gateway."""
import json
import os
import time
from urllib.parse import urlencode
from urllib.request import urlopen
from uuid import uuid4

from smoke import BrowserSession


def login(name):
    client = BrowserSession()
    client.login(name)
    return client


def wait_for_notices(reference):
    inbox = "http://127.0.0.1:" + os.environ.get("CAMPUS_MAILBOX_PORT", "18172") + "/api/v1"
    outstanding = {
        ("student1@campus.test", "座位预约因场地维修已取消"),
        ("student2@campus.test", "已签到教室开始维修"),
        ("applicant@campus.test", "已批准的教室预约遇到维修"),
        ("venuereview@campus.test", "已批准的教室预约遇到维修"),
    }
    examined = set()
    deadline = time.monotonic() + 60
    while outstanding and time.monotonic() < deadline:
        with urlopen(inbox + "/messages?limit=150", timeout=5) as response:
            messages = json.load(response)["messages"]
        for msg in messages:
            if msg["ID"] in examined:
                continue
            examined.add(msg["ID"])
            matches = {(to["Address"], msg["Subject"]) for to in msg["To"]} & outstanding
            if matches:
                with urlopen(inbox + "/message/" + msg["ID"], timeout=5) as response:
                    if reference in json.load(response)["Text"]:
                        outstanding.difference_update(matches)
        if outstanding:
            time.sleep(1)
    assert not outstanding, f"Missing SMTP messages for repair {reference}: {outstanding}"


def main():
    reporter, classmate, dispatch, technician, admin, ops, applicant, dept, venue = (
        login(name) for name in ("student1", "student2", "dispatcher", "tech1", "sysadmin",
                                 "ops", "applicant", "deptreview", "venuereview")
    )
    room = "rep-" + uuid4().hex[:10]
    clock = reporter.call("/api/rooms/time")
    assert clock["fixed"] and clock["hour"] == 9, "Run on disposable data at the documented 09:00 demo time"
    day = clock["date"]
    address = {"building": "综合教学楼", "floor": 2, "roomNumber": room.upper()}
    admin.call("/api/manage/rooms", body={"id": room, "name": room, "department": "CS", **address,
               "openHour": 8, "closeHour": 22, "weekdays": list(range(1, 8)), "enabled": True}, status=201)
    choice = next(r for r in reporter.call("/api/repairs/rooms") if r["id"] == room)
    assert all(choice[field] == value for field, value in address.items())
    seat = room + "-A"
    admin.call(f"/api/manage/rooms/{room}/seats",
               body={"id": seat, "label": "A", "outlet": "FIXED", "enabled": True}, status=201)

    def available(hour):
        query = urlencode({"date": day, "roomId": room, "startHour": hour, "endHour": hour + 1})
        return [s["id"] for s in reporter.call("/api/seats?" + query)]

    def reserve(user, hour, status=201):
        return user.call("/api/reservations", body={"date": day, "seatId": seat,
                         "startHour": hour, "endHour": hour + 1}, status=status)

    def file_report(description):
        ticket = reporter.call("/api/repairs", body={"roomId": room, "description": description}, status=201)
        assert all(ticket[field] == value for field, value in address.items())
        return ticket["id"]

    def act(user, ticket, operation, **body):
        return user.call(f"/api/repairs/{ticket}/{operation}", body=body)

    checked = reserve(classmate, 9)
    code = admin.call(f"/api/rooms/{room}/check-in-code")["code"]
    classmate.call(f"/api/reservations/{checked['id']}/check-in", body={"code": code})
    waiting = reserve(reporter, 11)

    def apply(hour):
        entry = applicant.call("/api/room-applications", body={"roomId": room, "date": day,
                    "startHour": hour, "endHour": hour + 1, "purpose": "教室联动验收"}, status=201)
        path = f"/api/room-applications/{entry['id']}/decisions"
        dept.call(path, body={"decision": "APPROVE", "reason": ""})
        return entry["id"], path

    approved, decision = apply(14)
    venue.call(decision, body={"decision": "APPROVE", "reason": ""})
    pending, pending_path = apply(16)
    first, second = file_report("门锁需修理"), file_report("窗框需检修")
    assert available(12) == [seat]
    for ticket in (first, second):
        assert "tech1" in dispatch.call(f"/api/repairs/{ticket}/technicians")
        act(dispatch, ticket, "assign", technician="tech1")
    assert available(12) == [seat], "Dispatch alone must leave the room open"
    for ticket in (first, second):
        assert act(technician, ticket, "start")["status"] == "IN_PROGRESS"

    reserve(reporter, 12, status=409)
    assert available(12) == []
    venue.call(pending_path, body={"decision": "APPROVE", "reason": ""}, status=409)
    progress = {r["id"]: r["status"] for r in applicant.call("/api/room-applications")}
    assert progress[approved] == "APPROVED" and progress[pending] == "VENUE_PENDING"
    booking = next(b for b in reporter.call("/api/reservations") if b["id"] == waiting["id"])
    assert booking["status"] == "CANCELLED_REPAIR" and booking["repairTicket"] == first
    assert any(b["id"] == checked["id"] and b["status"] == "CHECKED_IN" for b in classmate.call("/api/reservations"))
    statistics = ops.call(f"/api/operations/seat-stats?date={day}&roomId={room}")[0]
    assert (statistics["cancelled"], statistics["violations"], statistics["checkedIn"]) == (1, 0, 1)

    act(technician, first, "complete", note="门锁已更换")
    act(reporter, first, "return", note="门锁仍有松动")
    assert available(12) == []
    act(technician, first, "complete", note="已重新固定")
    assert act(reporter, first, "accept", rating=4, note="门锁恢复")["status"] == "CLOSED"
    assert available(12) == [], "The second open repair must continue blocking the room"
    act(technician, second, "complete", note="窗框已修复")
    assert available(12) == [], "A completed repair still requires acceptance"
    assert act(reporter, second, "accept", rating=5, note="验收通过")["rating"] == 5
    assert available(12) == [seat] and available(14) == []
    assert reserve(reporter, 11)["status"] == "RESERVED"

    source_path = f"/api/operations/seat-sources?seatId={seat}&date={day}"
    reporter.call(source_path, status=403)
    records = {(r["source"], r["sourceId"], r["action"]) for r in ops.call(source_path)}
    assert {("M3", first, "RELEASED"), ("M3", second, "RELEASED"),
            ("M2", approved, "APPROVED"), ("M1", waiting["id"], "CANCELLED_REPAIR")} <= records
    audit = admin.call("/api/audit?type=REPAIR&id=" + first)
    assert {"STARTED", "RETURNED", "ACCEPTED"} <= {item["action"] for item in audit}
    assert booking["repairReference"].startswith("BX-")
    wait_for_notices(booking["repairReference"])
    print("PASS two independent repairs, return and acceptance, seat cancellation without violation, "
          "existing room approval, traceable M1/M2/M3 records and four SMTP recipients")


if __name__ == "__main__":
    main()
