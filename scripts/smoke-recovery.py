"""Verify persisted commands across real service outages on a disposable Compose stack."""
import argparse
from contextlib import contextmanager
from datetime import date, timedelta
import json
import os
from pathlib import Path
import subprocess
import time
from urllib.parse import urlencode
from urllib.request import urlopen
from uuid import uuid4

ROOT = Path(__file__).resolve().parents[1]


def wait_for(label, check, timeout=90):
    deadline = time.monotonic() + timeout
    last_error = None
    while time.monotonic() < deadline:
        try:
            result = check()
            if result:
                return result
        except (AssertionError, OSError, ValueError) as error:
            last_error = error
        time.sleep(1)
    raise AssertionError(f"Timed out waiting for {label}") from last_error


class Stack:
    def __init__(self, project, env_file):
        self.command = ["docker", "compose", "-p", project]
        if env_file:
            self.command.extend(["--env-file", str(Path(env_file).resolve())])

    def run(self, *args):
        return subprocess.check_output([*self.command, *args], cwd=ROOT, text=True, timeout=120).strip()

    def port(self, service, internal):
        return self.run("port", service, str(internal)).rsplit(":", 1)[1]

    @contextmanager
    def stopped(self, service):
        self.run("stop", service)
        try:
            yield
        finally:
            self.run("start", service)


def check_recovery(stack):
    config = json.loads(stack.run("config", "--format", "json"))
    os.environ["CAMPUS_DEMO_PASSWORD"] = config["services"]["migrate"]["environment"]["CAMPUS_DEMO_PASSWORD"]
    os.environ["CAMPUS_WEB_PORT"] = stack.port("web", 80)
    inbox = f"http://127.0.0.1:{stack.port('mail', 8025)}/api/v1"
    from smoke import BrowserSession

    def login(user):
        session = BrowserSession()
        session.login(user)
        return session

    admin, student, applicant, dept, venue, dispatch, tech = map(login,
        ("sysadmin", "student1", "applicant", "deptreview", "venuereview", "dispatcher", "tech1"))
    clock = student.call("/api/rooms/time")
    assert clock["fixed"] and clock["hour"] == 9, "Use the fixed 09:00 demo clock on an isolated stack"
    room = admin.call("/api/manage/rooms", body={
        "name": "服务恢复演练教室", "building": "验收楼", "floor": 3, "roomNumber": uuid4().hex[:12],
        "department": "CS", "openHour": 8, "closeHour": 21, "weekdays": list(range(1, 8)), "enabled": True
    }, status=201)["id"]
    seat = admin.call(f"/api/manage/rooms/{room}/seats", body={
        "label": "A01", "outlet": "FIXED", "enabled": True
    }, status=201)["id"]
    day = (date.fromisoformat(clock["date"]) + timedelta(days=2)).isoformat()
    reserved = student.call("/api/reservations", body={
        "seatId": seat, "date": day, "startHour": 11, "endHour": 12
    }, status=201)
    application = applicant.call("/api/room-applications", body={
        "roomId": room, "date": day, "startHour": 14, "endHour": 15, "purpose": "课程研讨"
    }, status=201)
    decision = f"/api/room-applications/{application['id']}/decisions"
    for reviewer in (dept, venue):
        reviewer.call(decision, body={"decision":"APPROVE","reason":""})
    ticket = student.call("/api/repairs", body={"roomId":room, "description":"投影仪需要检修"}, status=201)
    path = f"/api/repairs/{ticket['id']}"
    dispatch.call(path + "/assign", body={"technician":"tech1"})

    def latest():
        return next(t for t in student.call("/api/repairs") if t["id"] == ticket["id"])

    def available(hour):
        query = urlencode({"roomId":room,"date":day,"startHour":hour,"endHour":hour+1})
        return any(s["id"] == seat for s in student.call("/api/seats?" + query))

    with stack.stopped("approval"):
        with stack.stopped("seat"):
            tech.call(path + "/start", body={}, status=503)
            assert latest()["pendingAction"] == "START"
            assert tech.call("/api/me")["username"] == "tech1"
            stack.run("restart", "repair")
            wait_for("persisted start after repair restart", lambda: latest()["pendingAction"] == "START")

        wait_for("seat block and command acknowledgement", lambda: latest()["status"] == "IN_PROGRESS")
        assert not available(12)
        booking = next(b for b in student.call("/api/reservations") if b["id"] == reserved["id"])
        assert booking["status"] == "CANCELLED_REPAIR" and booking["repairReference"] == ticket["reference"]
        tech.call(path + "/complete", body={"note":"检修完成"})

        acceptance = {"rating":5, "note":"试用正常"}
        with stack.stopped("seat"):
            student.call(path + "/accept", body=acceptance, status=503)
            assert latest()["pendingAction"] == "ACCEPT"
            student.call(path + "/return", body={"note":"重复处理"}, status=409)
        wait_for("release while approval is still offline", lambda: latest()["status"] == "CLOSED")
        assert student.call(path + "/accept", body=acceptance)["rating"] == 5
        assert available(12) and not available(14)
        assert [s["action"] for s in latest()["steps"]] == ["REPORTED","ASSIGNED","STARTED","COMPLETED","ACCEPTED"]

    def received():
        with urlopen(inbox+"/messages?limit=200",timeout=5) as reply:
            messages = json.load(reply)["messages"]
        for message in messages:
            if message["Subject"] != "已批准的教室预约遇到维修":
                continue
            if "applicant@campus.test" not in {a["Address"] for a in message["To"]}:
                continue
            with urlopen(inbox+"/message/"+message["ID"],timeout=5) as reply:
                body = json.load(reply)["Text"]
            if ticket["reference"] in body and application["reference"] in body:
                return True
        return False

    wait_for("delayed approval notification for the original application",received)
    print("PASS seat outage, repair restart, pending commands, safe retries, independent acceptance and delayed approval notification")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--project", default=os.environ.get("CAMPUS_COMPOSE_PROJECT") or os.environ.get("COMPOSE_PROJECT_NAME"),
                        help="Disposable Compose project to stop and restart during the test")
    parser.add_argument("--env-file", help="Environment file used to start this Compose stack")
    args = parser.parse_args()
    if not args.project or args.project in {"campus-shared-test","campus-stage1"}:
        parser.error("Choose a disposable Compose project explicitly")
    check_recovery(Stack(args.project,args.env_file))


if __name__ == "__main__":
    main()
