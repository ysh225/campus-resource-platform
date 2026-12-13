#!/usr/bin/env python3
"""Create or verify one isolated E2E fixture in the current Compose project."""

import argparse
import datetime as dt
import json
import os
from pathlib import Path
import subprocess
import sys
import uuid


ROOT = Path(__file__).resolve().parents[1]
PROJECT = os.environ.get("COMPOSE_PROJECT_NAME", "").strip()
FIXTURE_PATH = Path(
    os.environ.get(
        "CAMPUS_FIXTURE_MANIFEST",
        ROOT / "ci-artifacts" / "fixture.json",
    )
).resolve()
OBSERVATIONS_PATH = Path(
    os.environ.get(
        "CAMPUS_BUSINESS_OBSERVATIONS",
        ROOT / "ci-artifacts" / "business-observations.jsonl",
    )
).resolve()


def run(command: list[str], *, input_text: str | None = None) -> str:
    result = subprocess.run(
        command,
        cwd=ROOT,
        input=input_text,
        text=True,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        check=False,
    )
    if result.returncode != 0:
        raise RuntimeError(f"command failed: {command[0]} {command[1:3]}")
    return result.stdout.strip()


def compose(*args: str, input_text: str | None = None) -> str:
    return run(["docker", "compose", *args], input_text=input_text)


def sql(statement: str) -> str:
    return compose(
        "exec",
        "-T",
        "db",
        "psql",
        "-X",
        "-v",
        "ON_ERROR_STOP=1",
        "-qAt",
        "-U",
        "campus",
        "-d",
        "campus",
        input_text=statement,
    )


def literal(value: str) -> str:
    return "'" + value.replace("'", "''") + "'"


def require_project_identity() -> None:
    if not PROJECT.startswith("campus-e2e-"):
        raise RuntimeError("COMPOSE_PROJECT_NAME must identify an isolated campus-e2e run")
    container = compose("ps", "-q", "db")
    if not container:
        raise RuntimeError("db container is missing")
    project_label = run(
        [
            "docker",
            "inspect",
            "--format",
            '{{ index .Config.Labels "com.docker.compose.project" }}',
            container,
        ]
    )
    service_label = run(
        [
            "docker",
            "inspect",
            "--format",
            '{{ index .Config.Labels "com.docker.compose.service" }}',
            container,
        ]
    )
    health = run(
        ["docker", "inspect", "--format", "{{.State.Health.Status}}", container]
    )
    if project_label != PROJECT or service_label != "db" or health != "healthy":
        raise RuntimeError("db container identity is not trusted")
    identity = sql("SELECT current_database(), current_user;").split("|")
    if identity != ["campus", "campus"]:
        raise RuntimeError("database identity does not match the isolated CI target")
    migrations = int(sql("SELECT count(*) FROM flyway_schema_history;"))
    if migrations < 1:
        raise RuntimeError("Flyway history is missing")


def account_definition(run_id: str) -> list[dict[str, object]]:
    token = run_id[:16]
    return [
        {
            "role": "reporterA",
            "username": f"e2e_{token}_reporter_a",
            "accountRole": "STUDENT",
            "permissions": ["SEAT_BOOK", "ROOM_APPLY"],
            "seed": "student1",
        },
        {
            "role": "reporterB",
            "username": f"e2e_{token}_reporter_b",
            "accountRole": "STUDENT",
            "permissions": ["SEAT_BOOK", "ROOM_APPLY"],
            "seed": "student1",
        },
        {
            "role": "dispatcher",
            "username": f"e2e_{token}_dispatcher",
            "accountRole": "STAFF",
            "permissions": ["REPAIR_DISPATCH"],
            "seed": "dispatcher",
        },
        {
            "role": "technicianA",
            "username": f"e2e_{token}_tech_a",
            "accountRole": "STAFF",
            "permissions": ["REPAIR_WORK"],
            "seed": "tech1",
        },
        {
            "role": "technicianB",
            "username": f"e2e_{token}_tech_b",
            "accountRole": "STAFF",
            "permissions": ["REPAIR_WORK"],
            "seed": "tech2",
        },
        {
            "role": "admin",
            "username": f"e2e_{token}_admin",
            "accountRole": "STAFF",
            "permissions": [
                "AUTH_MANAGE",
                "ROOM_MANAGE",
                "SETTINGS_MANAGE",
                "AUDIT_READ",
            ],
            "seed": "sysadmin",
        },
        {
            "role": "deptReviewer",
            "username": f"e2e_{token}_dept_reviewer",
            "accountRole": "STAFF",
            "permissions": ["DEPT_APPROVE"],
            "seed": "deptreview",
        },
        {
            "role": "venueReviewer",
            "username": f"e2e_{token}_venue_reviewer",
            "accountRole": "STAFF",
            "permissions": ["VENUE_APPROVE"],
            "seed": "venuereview",
        },
    ]


def create_fixture() -> dict[str, object]:
    if FIXTURE_PATH.exists():
        raise RuntimeError("fixture manifest already exists")
    require_project_identity()
    run_id = uuid.uuid4().hex
    token = run_id[:16]
    accounts = account_definition(run_id)
    room_id = f"ci-m3e2e-{token}"
    seat_ids = [f"{room_id}-a01", f"{room_id}-a02"]
    building = f"CI E2E Fixture {token}"
    room_name = f"CI E2E Room {token}"
    room_number = f"CI-{token[:8].upper()}"
    usernames = [str(account["username"]) for account in accounts]
    seeds = [
        "student1",
        "dispatcher",
        "tech1",
        "tech2",
        "sysadmin",
        "deptreview",
        "venuereview",
    ]
    seed_list = ",".join(literal(seed) for seed in seeds)
    statements = [
        "BEGIN;",
        f"""DO $fixture$
BEGIN
  IF (SELECT count(*) FROM identity_account WHERE username IN ({seed_list})) <> {len(seeds)} THEN
    RAISE EXCEPTION 'fixture seed accounts are incomplete';
  END IF;
END
$fixture$;""",
    ]
    for account in accounts:
        username = literal(str(account["username"]))
        display = literal(f"CI fixture {token} {account['role']}")
        account_role = literal(str(account["accountRole"]))
        seed_name = literal(str(account["seed"]))
        statements.append(
            "INSERT INTO identity_account"
            "(username,display_name,department,role,password_hash) "
            f"SELECT {username},{display},'CS',{account_role},password_hash "
            f"FROM identity_account WHERE username={seed_name};"
        )
        if account["accountRole"] == "STAFF":
            statements.append(
                "INSERT INTO access_grant(username,role_name,scope,scope_value) "
                f"SELECT {username},role_name,scope,scope_value "
                f"FROM access_grant WHERE username={seed_name};"
            )

    admin_name = literal(
        next(
            str(account["username"])
            for account in accounts
            if account["role"] == "admin"
        )
    )
    statements.extend(
        [
            f"INSERT INTO seat_building(name) VALUES ({literal(building)});",
            "INSERT INTO seat_room"
            "(id,name,department,open_hour,close_hour,building,floor,room_number,weekdays,enabled,retired) "
            f"VALUES ({literal(room_id)},{literal(room_name)},'CS',8,22,"
            f"{literal(building)},80,{literal(room_number)},127,true,false);",
            "INSERT INTO seat_catalog(id,room_id,label,outlet,enabled,retired) VALUES "
            f"({literal(seat_ids[0])},{literal(room_id)},'A01','FIXED',true,false),"
            f"({literal(seat_ids[1])},{literal(room_id)},'A02','RAIL',true,false);",
            "INSERT INTO seat_room_manager(room_id,username) "
            f"VALUES ({literal(room_id)},{admin_name});",
        ]
    )
    detail = json.dumps(
        {
            "runId": run_id,
            "roomId": room_id,
            "building": building,
            "seatIds": seat_ids,
            "accounts": [
                {"role": account["role"], "username": account["username"]}
                for account in accounts
            ],
        },
        separators=(",", ":"),
    )
    statements.extend(
        [
            "INSERT INTO audit_event(actor,action,resource_type,resource_id,detail) "
            "VALUES ('ci-e2e-fixture','PREPARED','M3_E2E_FIXTURE',"
            f"{literal(run_id)},$detail${detail}$detail$);",
            f"""DO $fixture$
BEGIN
  IF (SELECT count(*) FROM identity_account WHERE username IN ({','.join(literal(name) for name in usernames)})) <> 8
     OR (SELECT count(*) FROM seat_room WHERE id={literal(room_id)}) <> 1
     OR (SELECT count(*) FROM seat_catalog WHERE room_id={literal(room_id)}) <> 2 THEN
    RAISE EXCEPTION 'fixture inventory is incomplete';
  END IF;
END
$fixture$;""",
            "COMMIT;",
            "SELECT 'PREPARED';",
        ]
    )
    result = sql("\n".join(statements))
    if result != "PREPARED":
        raise RuntimeError("fixture preparation did not return PREPARED")

    manifest = {
        "schemaVersion": 1,
        "owner": "verify-campus-resource-platform-fixture",
        "runId": run_id,
        "repoRoot": str(ROOT),
        "createdAtUtc": dt.datetime.now(dt.timezone.utc)
        .isoformat()
        .replace("+00:00", "Z"),
        "lifecycle": "READY",
        "targetDatabase": {
            "host": "db",
            "port": 5432,
            "databaseName": "campus",
        },
        "ownership": {
            "token": f"fixture-{token}",
            "building": building,
            "roomId": room_id,
            "seatIds": seat_ids,
            "usernames": usernames,
        },
        "accounts": [
            {
                "role": account["role"],
                "username": account["username"],
                "accountRole": account["accountRole"],
                "permissions": account["permissions"],
            }
            for account in accounts
        ],
        "room": {
            "id": room_id,
            "name": room_name,
            "department": "CS",
            "building": building,
            "floor": 80,
            "roomNumber": room_number,
            "seatIds": seat_ids,
        },
        "auditResourceType": "M3_E2E_FIXTURE",
        "succeeded": True,
        "failure": "",
    }
    FIXTURE_PATH.parent.mkdir(parents=True, exist_ok=True)
    temporary = FIXTURE_PATH.with_suffix(".tmp")
    temporary.write_text(
        json.dumps(manifest, ensure_ascii=False, indent=2) + "\n",
        encoding="utf-8",
    )
    temporary.replace(FIXTURE_PATH)
    print(
        json.dumps(
            {
                "prepared": True,
                "runId": run_id,
                "accountCount": len(accounts),
                "roomId": room_id,
            },
            separators=(",", ":"),
        )
    )
    return manifest


def verify_fixture() -> None:
    manifest = json.loads(FIXTURE_PATH.read_text(encoding="utf-8"))
    require_project_identity()
    run_id = str(manifest["runId"])
    room_id = str(manifest["room"]["id"])
    usernames = [str(account["username"]) for account in manifest["accounts"]]
    user_list = ",".join(literal(name) for name in usernames)
    seat_list = ",".join(literal(str(seat)) for seat in manifest["room"]["seatIds"])
    counts = sql(
        "SELECT "
        f"(SELECT count(*) FROM identity_account WHERE username IN ({user_list})),"
        f"(SELECT count(*) FROM seat_room WHERE id={literal(room_id)}),"
        f"(SELECT count(*) FROM seat_catalog WHERE room_id={literal(room_id)} AND id IN ({seat_list})),"
        "(SELECT count(*) FROM audit_event WHERE resource_type='M3_E2E_FIXTURE' "
        f"AND resource_id={literal(run_id)} AND action='PREPARED');"
    ).split("|")
    if counts != ["8", "1", "2", "1"]:
        raise RuntimeError("fixture verification failed")

    observations = 0
    business: dict[str, int] = {
        "repair": 0,
        "roomApplication": 0,
        "reservation": 0,
    }
    if OBSERVATIONS_PATH.exists():
        for line in OBSERVATIONS_PATH.read_text(encoding="utf-8").splitlines():
            if not line.strip():
                continue
            item = json.loads(line)
            kind = str(item["kind"])
            identifier = uuid.UUID(str(item["id"]))
            if kind == "repair":
                query = (
                    "SELECT count(*) FROM repair_order "
                    f"WHERE id={literal(str(identifier))}::uuid AND room_id={literal(room_id)} "
                    f"AND reporter IN ({user_list});"
                )
            elif kind == "roomApplication":
                query = (
                    "SELECT count(*) FROM room_application "
                    f"WHERE id={literal(str(identifier))}::uuid AND room_id={literal(room_id)} "
                    f"AND applicant IN ({user_list});"
                )
            elif kind == "reservation":
                query = (
                    "SELECT count(*) FROM seat_reservation "
                    f"WHERE id={literal(str(identifier))}::uuid "
                    f"AND (username IN ({user_list}) OR seat_id IN ({seat_list}));"
                )
            else:
                raise RuntimeError("unsupported business observation")
            if sql(query) != "1":
                raise RuntimeError("business observation is not owned by the fixture")
            observations += 1
            business[kind] += 1
    print(
        json.dumps(
            {
                "verified": True,
                "runId": run_id,
                "accounts": 8,
                "room": 1,
                "seats": 2,
                "audit": 1,
                "observations": observations,
                "business": business,
            },
            separators=(",", ":"),
        )
    )


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("--verify", action="store_true")
    args = parser.parse_args()
    if args.verify:
        verify_fixture()
    else:
        create_fixture()


if __name__ == "__main__":
    try:
        main()
    except Exception as error:
        print(f"CI fixture failed: {error}", file=sys.stderr)
        raise SystemExit(1)
