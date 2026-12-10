"""Exercise an M1 success with a lost HTTP reply in an already-running, disposable Compose stack."""

import argparse
from datetime import date, timedelta
import json
import os
from pathlib import Path
import subprocess
import tempfile
import time
from uuid import uuid4

# Only this application's successful hold response is discarded. Every request still reaches M1.
PROXY = """
const http = require('node:http');
http.createServer((req, reply) => {
  const headers = {...req.headers, host: 'seat:8080'};
  for (const k of ['connection','upgrade','http2-settings']) delete headers[k];
  const forward = http.request({hostname:'seat', port:8080, path:req.url, method:req.method, headers}, res => {
    if (req.method === 'PUT' && req.url.endsWith('/holds/' + process.env.APPLICATION_ID)
        && res.statusCode >= 200 && res.statusCode < 300) {
      res.once('end', () => {
        console.log('discarded successful hold response');
        reply.destroy();
      });
      res.resume();
      return;
    }
    reply.writeHead(res.statusCode, res.headers);
    res.pipe(reply);
  });
  forward.on('error', () => { reply.writeHead(503); reply.end(); });
  req.pipe(forward);
}).listen(8090);
"""


def command(*args):
    return subprocess.run(
        args, check=True, text=True, stdout=subprocess.PIPE
    ).stdout.strip()


def prepare(student, admin, department):
    room = "recover-" + uuid4().hex[:10]
    day = (
        date.fromisoformat(student.call("/api/rooms/time")["date"]) + timedelta(days=1)
    ).isoformat()
    admin.call(
        "/api/manage/rooms",
        body={
            "id": room,
            "name": "跨服务回执验证教室",
            "building": "验收楼",
            "floor": 1,
            "roomNumber": room.upper(),
            "openHour": 8,
            "closeHour": 21,
            "weekdays": list(range(1, 8)),
            "enabled": True,
        },
        status=201,
    )
    admin.call(
        f"/api/manage/rooms/{room}/seats",
        body={"label": "A01", "outlet": "NONE", "enabled": True},
        status=201,
    )
    application = student.call(
        "/api/room-applications",
        body={
            "roomId": room,
            "date": day,
            "startHour": 14,
            "endHour": 15,
            "purpose": "跨服务恢复验证",
        },
        status=201,
    )
    endpoint = f"/api/room-applications/{application['id']}/decisions"
    assert (
        department.call(endpoint, body={"decision": "APPROVE"})["status"]
        == "VENUE_PENDING"
    )
    return application["id"], endpoint


def wait_healthy(compose):
    for _ in range(90):
        cid = command(*compose, "ps", "-q", "approval")
        if (
            cid
            and command(
                "docker", "inspect", "--format", "{{.State.Health.Status}}", cid
            )
            == "healthy"
        ):
            return
        time.sleep(1)
    raise RuntimeError("Approval service did not return to health")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--project",
        required=True,
        help="Name of the disposable running Compose project",
    )
    parser.add_argument("--env-file", type=Path)
    args = parser.parse_args()
    root = Path(__file__).resolve().parents[1]
    compose = ["docker", "compose", "-p", args.project]
    if args.env_file:
        path = args.env_file.resolve(strict=True)
        compose.extend(["--env-file", str(path)])
        for line in path.read_text().splitlines():
            key, _, value = line.partition("=")
            if key == "CAMPUS_DEMO_PASSWORD":
                os.environ.setdefault(key, value.strip().strip("\"'"))
    compose.extend(["-f", str(root / "compose.yaml")])
    approval = command(*compose, "ps", "-q", "approval")
    if not approval:
        raise RuntimeError("Start the disposable Compose stack first")
    web_address = command(*compose, "port", "web", "80").splitlines()[0]
    os.environ["CAMPUS_WEB_PORT"] = web_address.rsplit(":", 1)[1]
    from smoke import BrowserSession

    student, admin, dept, venue = [BrowserSession() for _ in range(4)]
    for session, name in zip(
        [student, admin, dept, venue],
        ["student1", "sysadmin", "deptreview", "venuereview"],
    ):
        session.login(name)
    networks = json.loads(
        command(
            "docker",
            "inspect",
            "--format",
            "{{json .NetworkSettings.Networks}}",
            approval,
        )
    )
    (network,) = networks
    app, decision = prepare(student, admin, dept)
    proxy = "approval-reply-" + uuid4().hex[:10]
    command(
        "docker",
        "run",
        "--detach",
        "--rm",
        "--name",
        proxy,
        "--network",
        network,
        "-e",
        "APPLICATION_ID=" + app,
        "node:22-alpine",
        "node",
        "-e",
        PROXY,
    )
    try:
        with tempfile.TemporaryDirectory() as directory:
            override = Path(directory) / "proxy.json"
            override.write_text(
                json.dumps(
                    {
                        "services": {
                            "approval": {
                                "environment": {
                                    "CAMPUS_SEAT_URL": f"http://{proxy}:8090"
                                }
                            }
                        }
                    }
                )
            )
            try:
                command(
                    *compose,
                    "-f",
                    str(override),
                    "up",
                    "-d",
                    "--no-deps",
                    "--no-build",
                    "approval",
                )
                wait_healthy(compose)
                error = venue.call(decision, body={"decision": "APPROVE"}, status=503)
                assert "终审已受理" in error["message"], error
                assert "discarded successful hold response" in command(
                    "docker", "logs", proxy
                )
                row = next(
                    a for a in student.call("/api/room-applications") if a["id"] == app
                )
                assert row["status"] == "FINALIZING" and not row["canReview"], row
            finally:
                command(
                    *compose,
                    "up",
                    "-d",
                    "--no-deps",
                    "--no-build",
                    "--force-recreate",
                    "approval",
                )
                wait_healthy(compose)
        for _ in range(65):
            row = next(
                a for a in student.call("/api/room-applications") if a["id"] == app
            )
            if row["status"] == "APPROVED":
                break
            time.sleep(1)
        assert (
            row["status"] == "APPROVED"
            and sum(s["action"] == "APPROVED" for s in row["steps"]) == 1
        ), row
        # Count the original command's durable receipt, hold and approval notification.
        query = f"""SELECT (SELECT count(*) FROM seat_room_hold WHERE application_id='{app}' AND released_at IS NULL),
                    (SELECT count(*) FROM seat_hold_attempt WHERE application_id='{app}' AND rejection IS NULL),
                    (SELECT count(*) FROM notification_outbox WHERE business_key='room-app:{app}:APPROVED')"""
        assert (
            command(
                *compose,
                "exec",
                "-T",
                "db",
                "psql",
                "-XAt",
                "-U",
                "campus",
                "-d",
                "campus",
                "-c",
                query,
            )
            == "1|1|1"
        )
        print(
            "PASS M1 committed the hold; lost HTTP acknowledgement left M2 finalizing; "
            "restarted M2 recovered exactly one approval, hold and notification."
        )
    finally:
        command("docker", "rm", "-f", proxy)


if __name__ == "__main__":
    main()
