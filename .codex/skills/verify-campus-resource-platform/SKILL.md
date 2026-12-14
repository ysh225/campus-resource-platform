---
name: verify-campus-resource-platform
description: "Verify the Windows-native campus resource platform, especially M3 repair workflows and M1/M2 integration, using the existing smoke stack, Vite, and Playwright CLI."
---

# Verify campus resource platform

Use this skill when you need evidence that the current campus resource platform works from a user's point of view, especially M3 repairs, role visibility, multi-ticket repair blocks, pending cross-service synchronization, and M2/M1 integration. It is not a replacement for the team's Docker Compose deployment validation.

All commands run from the repository root. The helper scripts are in this skill directory; they derive the repository root from the current directory and use environment variables rather than machine-specific paths.

## Launch

The verified local topology is:

| Component | Address |
|---|---|
| platform | `127.0.0.1:8091` |
| seat / M1 | `127.0.0.1:8092` |
| approval / M2 | `127.0.0.1:8093` |
| repair / M3 | `127.0.0.1:8094` |
| local gateway | `127.0.0.1:18171` |
| isolated Mailpit SMTP / Web | `127.0.0.1:1125` / `8125` |
| verification Vite | `127.0.0.1:5176` |

`-ReuseCurrent` is disabled. The helper starts a fresh isolated stack or fails closed. Prepare `.env.local` with `CAMPUS_SMOKE_DB_*`, `CAMPUS_DEMO_PASSWORD`, an optional `CAMPUS_MAILPIT_EXE`, and a Java 21 `JAVA_HOME`. Build the executable jars once if needed:

```powershell
mvn -B -f backend/pom.xml package -DskipTests
& ".\.codex\skills\verify-campus-resource-platform\scripts\launch.ps1" -AllowDatabaseWrites
```

`launch.ps1` does not download software, install npm packages, create databases, or reset data. It refuses to start a new stack on occupied ports or while another launch or cleanup owns the worktree lock. Mailpit at 1125/8125 can be reused, or started with `-StartMailpit` when `CAMPUS_MAILPIT_EXE` is configured. Vite is launched on 5176 so the daily 5173/5175 instances are not disturbed.

The isolated launch requires the `campus_smoke` database and the existing jar artifacts. A successful launch writes a schema version 2 state manifest under a worktree-specific temporary directory and returns ready only after every service readiness endpoint and the gateway page responds. The manifest records a unique run ID, worktree root, sanitized database target, process identities, and inherited kernel ownership markers. It never stores passwords, tokens, the full environment, or raw command lines.

`-AllowDatabaseWrites` is a per-run authorization. It must be present explicitly for bootstrap and for every fixture prepare or finalize command; no environment variable can grant it.

### Fixture lifecycle

After a successful launch, prepare the M3 E2E fixture:

```powershell
$state = & ".\.codex\skills\verify-campus-resource-platform\scripts\find-state.ps1"
& ".\.codex\skills\verify-campus-resource-platform\scripts\fixture-prepare.ps1" `
  -StatePath $state -AllowDatabaseWrites
& ".\.codex\skills\verify-campus-resource-platform\scripts\fixture-validate.ps1" `
  -StatePath $state -CheckHttp
```

The manifest is `<state>.fixture.json`. It records the exact run ID, sanitized database identity, six disposable accounts, building, room, seats, permissions, and a run ownership token. It never stores a password, Cookie, token, or full environment.

The fixture reuses the local `CAMPUS_DEMO_PASSWORD` only as the test password. Treat that value as a test secret. Do not print it, copy it into Playwright artifacts, or commit it.

If preparation or the caller stops unexpectedly:

```powershell
& ".\.codex\skills\verify-campus-resource-platform\scripts\fixture-recover.ps1" -StatePath $state
```

Finalize fixture data before process cleanup:

```powershell
$runId = (Get-Content "$state.fixture.json" -Raw | ConvertFrom-Json).runId
& ".\.codex\skills\verify-campus-resource-platform\scripts\fixture-finalize.ps1" `
  -StatePath $state -AllowDatabaseWrites
& ".\.codex\skills\verify-campus-resource-platform\scripts\cleanup.ps1" -StatePath $state -ExpectedRunId $runId
```

Finalize fails closed when business rows still reference the owned room or accounts. In that case the manifest and business evidence are retained. The append-only fixture audit record is always retained.

### Business data lifecycle

Business rows created by M3 E2E tests use a separate inventory and deletion authorization. Keep `CAMPUS_BUSINESS_OBSERVATIONS` pointed at the run-specific observation file while tests run:

```powershell
$env:CAMPUS_BUSINESS_OBSERVATIONS = "$state.business-observations.jsonl"
```

After the tests, inventory the exact run-owned business rows while the services are still running:

```powershell
& ".\.codex\skills\verify-campus-resource-platform\scripts\fixture-business-inventory.ps1" `
  -StatePath $state
```

This writes `$state.business.json`. It records exact repair, application, reservation, command, block, notification, and observation identifiers. It never trusts an ID supplied by a test unless the database independently shows it belongs to the Fixture accounts or room.

Stop the services before deleting business data:

```powershell
& ".\.codex\skills\verify-campus-resource-platform\scripts\cleanup.ps1" `
  -StatePath $state -ExpectedRunId $runId
```

Process cleanup removes `state.json` but deliberately preserves the Fixture and business manifests. Verify that the stopped-run inventory is still recoverable:

```powershell
& ".\.codex\skills\verify-campus-resource-platform\scripts\fixture-business-recover.ps1" `
  -StatePath $state
```

Business deletion requires both explicit switches:

```powershell
& ".\.codex\skills\verify-campus-resource-platform\scripts\fixture-business-finalize.ps1" `
  -StatePath $state `
  -AllowDatabaseWrites `
  -AllowBusinessDataDeletion
```

The finalizer refuses when the state still exists, a verification port is occupied, another database session is active, inventory changed after the manifest, foreign data references Fixture resources, or the Fixture ownership audit is missing. It deletes only the exact inventoried IDs in one transaction, asserts zero rows afterward, and preserves `audit_event`.

`fixture-finalize.ps1` keeps its conservative behavior. It never deletes business data and does not accept `-AllowBusinessDataDeletion`.

### Repair command lifecycle

WP-03 records durable `START`, `ACCEPT`, and `NOTIFY` delivery state in `repair_command`:

```text
PENDING -> RETRYABLE/UNCERTAIN -> SUCCEEDED
                         \-> NEEDS_REVIEW -> manual recheck -> PENDING
REJECTED -> explicit operation request -> PENDING
```

`attempt_count` is the retry-budget counter and can reset only after explicit review/requeue. `fencing_token` is a monotonic `bigint` execution identifier that is never reset. `review`/`requeue` immediately invalidate old executions by advancing the token. Delivery uses a short database claim with `lease_until`, performs HTTP outside a local transaction, and finalizes local business state only after a fenced check plus acknowledgement. Never use `attempt_count` as a fencing token.

Read the current command state without changing it:

```sql
SELECT order_id,operation,status,attempt_count,first_attempt_at,last_attempt_at,
       last_http_status,last_error_code,ever_uncertain,retry_at,review_since,completed_at
FROM repair_command
WHERE order_id = '<ticket UUID>'
ORDER BY operation;
```

Run this only against the current run-owned `campus_smoke` target. Never manually update the status to make a test pass. `PENDING`, `RETRYABLE`, and `UNCERTAIN` are eligible for automatic delivery; `NEEDS_REVIEW` is not. `NOTIFY` never blocks the core repair workflow.

V23 adds fencing and lease columns and normalizes terminal rows so an old M3 worker cannot select them. Do not modify V22 or any earlier applied migration. The V22 trigger comment is historical and is not a rollback guarantee: stop old M3 workers, apply V23, then start contract-compatible new services. Old and new M3 must not run in parallel, and rollback to the old M3 binary is not supported after terminal-state retry rows have been introduced.

The guarded recheck endpoint is:

```text
POST /api/repairs/<ticket UUID>/commands/<START|ACCEPT|NOTIFY>/review
```

The assigned technician may recheck `START`, the reporter may recheck `ACCEPT`, and a room-scoped dispatcher may recheck `NOTIFY`. A successful HTTP call only means the command was requeued and synchronously attempted. Confirm success from the work-order business state and the receipt, not from the endpoint response.

M1 exposes a read-only receipt:

```text
GET /internal/seat/rooms/<room>/repairs/<ticket UUID>/receipt
```

It returns the requested ticket and room, actual block room, existence, block/release times, affected application IDs, and fencing state. A missing receipt is not proof that START produced no effect. A released or fenced block is not a valid START receipt. ACCEPT requires a released block in the same room; a 204 from release alone is insufficient.

For a run interrupted after process cleanup, use `fixture-business-recover.ps1` before any explicit cleanup. Preserve commands in `PENDING`, `RETRYABLE`, `UNCERTAIN`, or `NEEDS_REVIEW`; they are recovery evidence, not disposable rows. If the services are stopped and ownership is proven, `fixture-business-finalize.ps1` may remove the exact inventory after its normal double authorization. Append-only audit rows remain.

Do not claim response-loss coverage from a mock alone. WP-02c must use a minimal test-only proxy for the real M1/M2 successful-response loss windows and keep the diagnostic output free of credentials.

`fault-proxy.ps1 -Action Enable` requires a clean Fixture run: it rejects the request if the run's room or accounts already contain repair orders, holds, applications, reservations, or notification outbox rows. Run `repair-failure-contracts.spec.ts` on a separate cold-started run from normal E2E and WP-02b. Keep the default 14-test discovery unchanged; WP-02c remains explicitly opt-in.

### Teardown

Use the cleanup script after every run:

```powershell
& ".\.codex\skills\verify-campus-resource-platform\scripts\cleanup.ps1"
```

Cleanup takes the worktree lock, rejects unknown state schemas and foreign worktrees, verifies PID, UTC start time, executable path, and run ownership, then stops recorded processes and verified descendants. It removes state only after every owned process is stopped or confirmed exited. Evidence under `docs/m3-current-state-2026-12-10/verification-runs/` is never removed.

## Doctor

Run this before driving an unfamiliar or uncertain stack:

```powershell
& ".\.codex\skills\verify-campus-resource-platform\scripts\doctor.ps1"
```

The doctor checks the repository, `.env.local` key presence, Java/Node/Playwright availability, service readiness, gateway health, Mailpit, frontend proxy configuration, browser URL, current Git commit, and whether the current state manifest is trusted. It prints a JSON report without passwords or tokens. A non-ready report is a valid result; do not weaken checks by substituting a different database or service.

Doctor does not start, stop, migrate, or modify anything.

## Drive

Use Playwright CLI with Chromium and one named session per role. Always capture a fresh snapshot before choosing an element reference:

```powershell
cmd /c playwright-cli.cmd -s=student1 open http://127.0.0.1:5176 --browser=chromium --headed
cmd /c playwright-cli.cmd -s=student1 snapshot --filename "$evidence/snapshots/student-login.yml"
```

The stable user-visible handles in this app are accessible names such as `校园账号`, `密码`, `登录`, `退出登录`, `物业报修`, `新建报修`, `报修教室`, `故障描述`, `提交报修`, `刷新工单`, `验收通过`, `退回返修`, and `确认验收`. Prefer `find` and snapshot references over CSS or page coordinates:

```powershell
cmd /c playwright-cli.cmd -s=student1 find "物业报修"
cmd /c playwright-cli.cmd -s=student1 click <ref-from-snapshot>
```

Role sessions are independent browser contexts. Use `student1`, `student2`, `dispatcher`, `tech1`, `tech2`, `applicant`, `deptreview`, `venuereview`, `sysadmin`, `ops`, and a new session name for a repeated role when testing multiple accounts.

Read the feature map before choosing a journey:

- `features/normal-repair.md`
- `features/roles-and-reassignment.md`
- `features/multi-ticket-blocks.md`
- `features/pending-recovery.md`
- `features/production-build.md`

The three-source evidence standard applies:

1. A real user action in Chromium.
2. The resulting page state, API response, and Console entry.
3. A side effect in the database, Mailpit, audit, or another participating service.

Do not call an API endpoint in place of a browser action when the feature is defined as a browser journey. API setup for a room, seed account, or fault precondition is allowed when the feature file explicitly labels it as setup.

## Evidence

Create a run directory before driving:

```powershell
$evidence = & ".\.codex\skills\verify-campus-resource-platform\scripts\new-evidence.ps1" -Label m3
```

The helper creates:

```text
docs/m3-current-state-2026-12-10/verification-runs/<timestamp>/
  metadata.json
  snapshots/
  screenshots/
  network/
  console/
  database/
  mail/
  notes/
```

The run directory is created under the ignored investigation directory when that directory is ignored by the current worktree. If the current worktree does not ignore it, the helper falls back to `%TEMP%/campus-resource-platform-verify/evidence`; pass `-EvidenceRoot` to choose another local directory. Save page snapshots with `playwright-cli snapshot --filename`, screenshots with `--full-page`, and request/Console output under the matching directories. For API evidence, save the status, duration, response body, and correlation number; never save cookies, CSRF values, passwords, or the internal service token.

For database evidence, use `psql` against `campus_smoke` and query by the unique room, reporter, or BX reference created by this run. Never query or mutate `campus`. For mail evidence, query Mailpit at `http://127.0.0.1:8125` and match the BX/JS/ZW reference from the same run.

The proof is incomplete if only the final DOM is captured. Capture the initiating action, the transition/feedback, and the observable final state. Preserve the run directory after cleanup.

## Cleanup

Run:

```powershell
& ".\.codex\skills\verify-campus-resource-platform\scripts\cleanup.ps1"
```

Cleanup never kills processes by name or listening port. It verifies the recorded PID, UTC start time, executable path, worktree root, run ID, and ownership flag. It stops only processes and verified descendants started by `launch.ps1`, closes this run's named Playwright sessions with `close`, removes the temporary state manifest only after process cleanup succeeds, and leaves the evidence directory intact. It does not remove test rooms or audit rows from `campus_smoke`; those are append-only evidence unless a separate reviewed database reset is explicitly requested.

Finalize the fixture before cleanup so this run's accounts, grants, building, room, seats, sessions, and outbox rows are removed through the guarded ownership path. Audit records remain.

## Helpers

- `scripts/launch.ps1` launches the verification frontend and, when requested, the isolated native services.
- `scripts/find-state.ps1` prints the current worktree's default verification State path after checking it exists.
- `scripts/doctor.ps1` performs read-only readiness and tool checks.
- `scripts/cleanup.ps1` validates the current worktree run and stops only recorded processes and verified descendants.
- `scripts/run-state.ps1` defines the version 2 run manifest, atomic save, worktree lock, and process-tree verification.
- `scripts/process-ownership.ps1` provides suspended process creation and startup-only Job Object protection.
- `scripts/new-evidence.ps1` creates the evidence layout and metadata.
- `scripts/gateway.js` preserves the browser-facing `/api` paths to the four services.
- `scripts/fixture-prepare.ps1`, `fixture-validate.ps1`, `fixture-recover.ps1`, and `fixture-finalize.ps1` own the guarded database fixture lifecycle.
- `scripts/fixtures.ps1` is the single database write boundary for fixture lifecycle operations.
- `scripts/fixture-http-probe.py` performs no browser login; it validates fixture accounts, grants, and room visibility through the Vite proxy.
- `scripts/fixture-business-inventory.ps1` discovers and records exact run-owned business IDs.
- `scripts/fixture-business-recover.ps1` verifies a stopped run's business inventory without changing data.
- `scripts/fixture-business-finalize.ps1` performs explicitly authorized transactional business cleanup and Fixture cleanup.
- `scripts/fault-seat.ps1` performs Windows-only, run-owned seat stop/start and read-only repair inspection for opt-in fault E2E.
- `scripts/prepare-room.py` is a legacy helper and must not be used as a fixture entry point.

The helpers deliberately use `JAVA_HOME`, `CAMPUS_PSQL`, `npm.cmd`, `node`, `python`, `psql`, `playwright-cli.cmd`, `CAMPUS_SMOKE_DB_*`, `CAMPUS_DEMO_PASSWORD`, and `CAMPUS_MAILPIT_EXE` from the environment or the repository's ignored `.env.local`. They do not contain a personal checkout path or fixed process IDs.

## Linux CI

GitHub Actions reuses `compose.yaml` with a unique `campus-e2e-<run-id>-<attempt>` project. It does not load `.env.local` and does not use the Windows Job Object, Ownership Event, Handoff, or PowerShell Fixture scripts.

The browser path is:

```text
Chromium -> http://127.0.0.1:5176
  -> compose web container (production Vite build served by Nginx)
  -> platform / seat / approval / repair
  -> run-scoped campus PostgreSQL container
```

`deploy/ci-fixture.py` verifies the Compose project label, database container health, `current_database()`, `current_user()`, and Flyway history before creating eight run-specific accounts, one building, one room, two seats, grants, and the Fixture audit. Its manifest uses the CI-only `db:5432/campus` target and is accepted by `fixture.ts` only when `CI=true`.

CI runs all 14 formal Playwright tests with one worker and zero retries. A successful run verifies the Fixture inventory and every business observation against the run accounts/room. Success, failure, and cancellation all execute `docker compose down -v --remove-orphans`; cleanup then asserts no containers remain with this project's Compose label. No global Docker prune is used.
