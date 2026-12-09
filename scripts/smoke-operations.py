"""Check room management, live scope changes, statistics and audit through the gateway."""
from urllib.parse import urlencode
from uuid import uuid4

from smoke import BrowserSession


def grant_room_management(admin, room_id, role_name):
    role = {"name": role_name, "permissions": ["ROOM_MANAGE"]}
    admin.call("/api/access/roles", body=role, status=201)
    requested = {
        "username": "student2",
        "role": role_name,
        "scope": "ROOM",
        "scopeValue": room_id,
    }
    admin.call("/api/access/grants", body=requested, status=201)

    catalog = admin.call("/api/access/catalog")
    assert role in catalog["roles"], "Role permissions were not persisted"
    matches = [
        grant for grant in catalog["grants"]
        if all(grant[field] == value for field, value in requested.items())
    ]
    assert len(matches) == 1, f"Expected one room grant for student2, found {matches}"
    return matches[0]["id"]


def check_seat_lifecycle(student, room_id):
    managed_rooms = student.call("/api/manage/rooms")
    assert {room["id"] for room in managed_rooms} == {room_id}, "Room grant exceeded its scope"
    student.call("/api/manage/rooms/library/seats", status=403)

    catalog_path = f"/api/manage/rooms/{room_id}/seats"
    seat = {"id": f"{room_id}-01", "label": "01", "outlet": "RAIL", "enabled": True}
    created = student.call(catalog_path, body=seat, status=201)
    assert created["id"] == seat["id"] and created["enabled"], "Seat creation failed"
    assert student.call(catalog_path) == [created], "Created seat is missing from its room"

    updated = student.call(f"{catalog_path}/{seat['id']}", body={**seat, "outlet": "FIXED"}, method="PUT")
    assert updated["outlet"] == "FIXED", "Seat outlet did not change"
    student.call(f"{catalog_path}/{seat['id']}", method="DELETE", status=204)
    archived = student.call(catalog_path)
    assert len(archived) == 1 and archived[0]["id"] == seat["id"], "Seat history was lost"
    assert archived[0]["retired"] and not archived[0]["enabled"], "Archived seat is still enabled"


def main():
    admin = BrowserSession()
    admin.login("sysadmin")
    student = BrowserSession()
    student.login("student2")
    operator = BrowserSession()
    operator.login("ops")

    suffix = uuid4().hex[:8]
    room = {
        "name": f"验收教室 {suffix}",
        "building": "运营验收楼",
        "floor": 2,
        "roomNumber": f"QA-{suffix.upper()}",
        "department": "CS",
        "openHour": 8,
        "closeHour": 21,
        "weekdays": [1, 2, 3, 4, 5],
        "enabled": True,
    }
    created = admin.call("/api/manage/rooms", body=room, status=201)
    assert all(created[field] == value for field, value in room.items()), "Room configuration differs"
    room_id = created["id"]
    room_path = f"/api/manage/rooms/{room_id}"
    try:
        grant_rooms = admin.call("/api/access/catalog")["rooms"]
        assert any(r["id"] == room_id and r["enabled"] and r["roomNumber"] == room["roomNumber"]
                   for r in grant_rooms), "Grant picker is missing the registered room and its address"
        student.call(f"{room_path}/seats", status=403)
        role_name = f"验收教室管理-{suffix}"
        grant_id = grant_room_management(admin, room_id, role_name)
        try:
            check_seat_lifecycle(student, room_id)
            seat = student.call(f"{room_path}/seats", body={"label":"A02", "outlet":"NONE", "enabled":True}, status=201)
            listed = operator.call(f"/api/operations/rooms/{room_id}/seats")
            assert any(row["id"] == seat["id"] and row["label"] == "A02" for row in listed)
            student.call(f"/api/operations/rooms/{room_id}/seats", status=403)
        finally:
            admin.call(f"/api/access/grants/{grant_id}", method="DELETE", status=204)

        student.call(f"{room_path}/seats", status=403)
        audit_query = urlencode({"type": "ROLE", "id": role_name})
        entries = admin.call(f"/api/audit?{audit_query}")
        assert [(e["actor"], e["action"], e["id"]) for e in entries] == [
            ("sysadmin", "ROLE_CREATED", role_name)
        ], "Role creation audit does not match the requested role"
        student.call("/api/audit", status=403)

        day = student.call("/api/rooms/time")["date"]
        stats_query = urlencode({"date": day, "roomId": room_id})
        stats_path = f"/api/operations/seat-stats?{stats_query}"
        student.call(stats_path, status=403)
        stats = operator.call(stats_path)
        assert len(stats) == 1 and stats[0]["roomId"] == room_id, "Room statistics filter failed"
        for field in ("reservations", "checkedIn", "violations", "cancelled"):
            assert stats[0][field] == 0, f"New room unexpectedly has {field}: {stats[0][field]}"
    finally:
        admin.call(room_path, method="DELETE", status=204)

    archived_rooms = [r for r in admin.call("/api/manage/rooms") if r["id"] == room_id]
    assert len(archived_rooms) == 1 and archived_rooms[0]["retired"], "Room did not retire"
    print("PASS catalog lifecycle, live scoped grant and revocation, statistics and audit isolation")


if __name__ == "__main__":
    main()
