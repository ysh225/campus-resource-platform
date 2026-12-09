"""Exercise both approval levels and verify inventory, audit history and SMTP delivery."""
from datetime import date, timedelta
import json
import os
import time
from urllib.parse import urlencode
from urllib.request import urlopen
from uuid import uuid4

from smoke import BrowserSession


def login(username):
    session = BrowserSession()
    session.login(username)
    return session


def available_seat_ids(student, day, room_id, start_hour, end_hour):
    query = urlencode({
        "date": day,
        "roomId": room_id,
        "startHour": start_hour,
        "endHour": end_hour,
    })
    return [seat["id"] for seat in student.call(f"/api/seats?{query}")]


def check_approval_email(application_id):
    mailbox_port = os.environ.get("CAMPUS_MAILBOX_PORT", "18172")
    mailbox = f"http://127.0.0.1:{mailbox_port}/api/v1"
    recipient = "student1@campus.test"
    deadline = time.monotonic() + 45
    while time.monotonic() < deadline:
        with urlopen(f"{mailbox}/messages?limit=100", timeout=5) as response:
            messages = json.load(response)["messages"]
        for message in messages:
            if message["Subject"] != "教室申请已批准":
                continue
            if recipient not in {address["Address"] for address in message["To"]}:
                continue
            with urlopen(f"{mailbox}/message/{message['ID']}", timeout=5) as response:
                body = json.load(response)["Text"]
            if application_id in body:
                return
        time.sleep(0.5)
    raise AssertionError(f"Approval email for {application_id} did not reach {recipient} within 45 seconds")


def main():
    admin = login("sysadmin")
    student = login("student1")
    department_reviewer = login("deptreview")
    venue_reviewer = login("venuereview")

    room_id = f"m2-{uuid4().hex[:8]}"
    seat_id = f"{room_id}-01"
    room = {
        "id": room_id,
        "name": "整室验收",
        "building": "审批验收楼",
        "floor": 2,
        "roomNumber": room_id.upper(),
        "department": "CS",
        "openHour": 8,
        "closeHour": 21,
        "weekdays": list(range(1, 8)),
        "enabled": True,
    }
    created_room = admin.call("/api/manage/rooms", body=room, status=201)
    assert created_room["id"] == room_id and created_room["enabled"], "Room setup failed"
    seat = {"id": seat_id, "label": "01", "outlet": "FIXED", "enabled": True}
    created_seat = admin.call(f"/api/manage/rooms/{room_id}/seats", body=seat, status=201)
    assert created_seat["id"] == seat_id and created_seat["enabled"], "Seat setup failed"

    today = date.fromisoformat(student.call("/api/rooms/time")["date"])
    day = (today + timedelta(days=1)).isoformat()
    form = {"roomId": room_id, "date": day, "startHour": 14, "endHour": 16, "purpose": "课程研讨"}
    applications = "/api/room-applications"
    choice = next(r for r in student.call(applications + "/rooms") if r["id"] == room_id)
    location = {key: room[key] for key in ("building", "floor", "roomNumber")}
    assert all(choice[key] == value for key, value in location.items()), "Application room has a different address"
    department_reviewer.call(applications, body=form, status=403)
    application = student.call(applications, body=form, status=201)
    application_id = application["id"]
    assert application["roomId"] == room_id and application["applicant"] == "student1"
    assert application["status"] == "DEPT_PENDING", "Submitted application did not enter initial review"

    decisions = f"{applications}/{application_id}/decisions"
    approve = {"decision": "APPROVE", "reason": "验收同意"}
    venue_reviewer.call(decisions, body=approve, status=403)
    first_review = department_reviewer.call(decisions, body=approve)
    assert first_review["status"] == "VENUE_PENDING", "Department approval did not open venue review"
    assert available_seat_ids(student, day, room_id, 14, 15) == [seat_id], "First review blocked the seat"

    final_review = venue_reviewer.call(decisions, body=approve)
    assert final_review["status"] == "APPROVED", "Venue review did not approve the application"
    assert all(final_review[key] == value for key, value in location.items()), "Approved room address changed"
    assert available_seat_ids(student, day, room_id, 14, 15) == [], "Whole-room hold did not hide the seat"
    booking = {"date": day, "startHour": 14, "endHour": 15, "seatId": seat_id}
    conflict = student.call("/api/reservations", body=booking, status=409)
    assert "整间教室" in conflict["message"], "Direct booking did not identify the whole-room hold"
    assert available_seat_ids(student, day, room_id, 16, 17) == [seat_id], "Hold blocked the adjacent slot"

    audit_query = urlencode({"type": "ROOM_APPLICATION", "id": application_id})
    entries = admin.call(f"/api/audit?{audit_query}")
    chronological = sorted(entries, key=lambda entry: entry["sequence"])
    assert [(entry["action"], entry["actor"]) for entry in chronological] == [
        ("SUBMITTED", "student1"),
        ("DEPT_APPROVED", "deptreview"),
        ("APPROVED", "venuereview"),
    ], "Audit history does not match the accepted approval sequence"
    check_approval_email(application_id)
    print("PASS two-level approval, atomic occupancy, adjacent slot, audit and actual SMTP delivery")


if __name__ == "__main__":
    main()
