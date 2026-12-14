# Playwright Test infrastructure

This directory contains the project-local Playwright Test setup and formal authentication E2E specifications (`WP-02a-1A` / `WP-02a-1B`).

## Specifications

- `e2e/specs/auth.spec.ts`: formal Chromium authentication, session persistence, BrowserContext isolation, role visibility, and CSRF/Cookie contract tests (`AUTH-01` through `AUTH-07`).
- `e2e/specs/repair.spec.ts`: M3 core repair creation, BX references, full lifecycle, persistence, return/rework, technician reassignment, and multi-role permission isolation (`M3-E2E-01` through `M3-E2E-05`, `M3-E2E-08`).
- `e2e/specs/repair-integration.spec.ts`: same-room dual repair tickets with independent M1 blocks and M1/M2 cross-module integration (`M3-E2E-06`, `M3-E2E-07`).
- `e2e/specs/repair-recovery.spec.ts`: opt-in M1 (`seat-service`) outage, pending feedback, duplicate-submit guard, automatic polling recovery without manual refresh, and post-recovery consistency (`WP-02b`, excluded from default `npm run test:e2e` / CI unless `CAMPUS_ENABLE_FAULT_E2E=true`).
- `e2e/specs/repair-failure-contracts.spec.ts`: opt-in WP-02c real cross-service failure contract E2E using the test-only loopback proxy (`fault-proxy.js` / `fault-proxy.ps1`) to verify real M1/M2 committed response loss (`START`, `ACCEPT`, `NOTIFY`), malformed 200 replies after commit, `NEEDS_REVIEW` polling stop, manual review RBAC, and safe recovery (excluded from default `npm run test:e2e` / CI unless `CAMPUS_ENABLE_FAULT_E2E=true`).
- `e2e/fault.ts`, `e2e/fault-proxy.ts`: safe wrappers invoking `.codex/skills/verify-campus-resource-platform/scripts/fault-seat.ps1` and `fault-proxy.ps1` with explicit run-ownership and opt-in guards (`CAMPUS_ENABLE_FAULT_E2E=true`, `CAMPUS_FAULT_INJECTION=true`, `CAMPUS_ALLOW_DB_WRITES=true`, `CAMPUS_FAULT_STATE_PATH`).
- `e2e/auth.ts`, `e2e/repair-helpers.ts`: sanitized login/logout and M3 UI helpers (entering passwords via `locator.evaluate` so Playwright HTML reports never record plaintext passwords in step titles) and console/network diagnostics.
- `e2e/fixture.ts`, `e2e/business.ts`: strict loader for the Verification Skill's `READY` fixture manifest and safe business-observation recorder.

## Commands

Run commands from `frontend`:

```powershell
npm.cmd test
npm.cmd run typecheck:e2e
npm.cmd run test:e2e
```

`npm.cmd test` runs Vitest unit tests only. `npm.cmd run test:e2e` runs Playwright Test from `e2e/specs`.

## Service ownership

Playwright does not start, stop, reset, or migrate the application services. Start the required backend stack, database, Mailpit, and Vite server separately before running a specification.

The browser base URL is configured with `PLAYWRIGHT_BASE_URL`:

```powershell
$env:PLAYWRIGHT_BASE_URL = 'http://127.0.0.1:5176'
npm.cmd run test:e2e
```

The default is `http://127.0.0.1:5176`. The configuration rejects non-loopback hosts and URLs containing credentials.

## Test code boundaries

- Put Playwright specifications under `e2e/specs`.
- Keep Vitest tests under `tests`.
- Run `npm.cmd run typecheck:e2e` before handing off or reviewing E2E code.
- Do not load `.env.local` from Playwright configuration.
- Do not log passwords, cookies, CSRF tokens, or authorization headers.
- Do not put credentials in test titles, annotations, snapshots, or attachments.

Chromium, screenshots, traces, and reports are local verification artifacts. `test-results` and `playwright-report` are ignored by Git. Trace files can contain request metadata, so inspect and sanitize them before sharing outside the project.

Business workflow specifications cover the approved M3 repair, approval, and reservation journeys. Authentication specifications (`e2e/specs/auth.spec.ts`) explicitly disable Playwright trace capture (`test.use({ trace: 'off' })`) so plaintext passwords, Session Cookies, and CSRF tokens are never written to `trace.zip`.

## Owned fixture contract

M3 E2E tests consume one run-owned fixture prepared by the Verification Skill. Prepare it before Playwright:

```powershell
$env:PLAYWRIGHT_BASE_URL = 'http://127.0.0.1:5176'
$state = & ".\.codex\skills\verify-campus-resource-platform\scripts\find-state.ps1"
& ".\.codex\skills\verify-campus-resource-platform\scripts\fixture-prepare.ps1" `
  -StatePath $state -AllowDatabaseWrites
& ".\.codex\skills\verify-campus-resource-platform\scripts\fixture-validate.ps1" `
  -StatePath $state -CheckHttp

$env:CAMPUS_FIXTURE_MANIFEST = "$state.fixture.json"
$env:CAMPUS_DEMO_PASSWORD = (Get-Content ".env.local" |
  Where-Object { $_ -match '^CAMPUS_DEMO_PASSWORD=' } |
  ForEach-Object { ($_ -split '=', 2)[1] })
```

Import `loadCampusFixture`, `fixtureAccount`, or `fixtureCredentials` from `e2e/fixture.ts`. The loader rejects a missing, malformed, non-READY, or non-`campus_smoke` manifest. It does not read `.env.local`.

Available roles are `reporterA`, `reporterB`, `dispatcher`, `technicianA`, `technicianB`, `admin`, `deptReviewer`, and `venueReviewer`. Use `manifest.room.id` and `manifest.room.seatIds`; do not infer ownership from a name prefix.

`fixtureCredentials` reads the password only from `CAMPUS_DEMO_PASSWORD`. Never put the returned object into titles, annotations, attachments, snapshots, traces, reports, or error messages. Clear both fixture environment variables after the test process exits:

```powershell
Remove-Item Env:CAMPUS_FIXTURE_MANIFEST
Remove-Item Env:CAMPUS_DEMO_PASSWORD
& ".\.codex\skills\verify-campus-resource-platform\scripts\fixture-finalize.ps1" `
  -StatePath $state -AllowDatabaseWrites
& ".\.codex\skills\verify-campus-resource-platform\scripts\cleanup.ps1" `
  -StatePath $state
```

The finalizer is conservative. If repair orders, applications, reservations, holds, or repair blocks still reference the fixture, it preserves the manifest and returns failure instead of deleting business evidence. The later E2E work package must explicitly decide whether those rows are evidence to retain or implement a separately reviewed business-data cleanup.

## Business data observations

For tests that create repair orders, room applications, or reservations, set a run-specific observation file:

```powershell
$env:CAMPUS_BUSINESS_OBSERVATIONS = "$state.business-observations.jsonl"
```

Record only safe identifiers through `recordBusinessObservation` from `e2e/business.ts`:

```ts
import { recordBusinessObservation } from './business'

recordBusinessObservation({
  kind: 'repair',
  id: repair.id,
  reference: repair.reference,
  label: 'ticket-one',
})
```

The helper writes kind, UUID, BX/JS/ZW reference, and an optional short label. It does not write request bodies, passwords, Cookies, CSRF values, or descriptions.

The observation file is diagnostic evidence, not an ownership authority. After tests:

```powershell
& ".\.codex\skills\verify-campus-resource-platform\scripts\fixture-business-inventory.ps1" `
  -StatePath $state
& ".\.codex\skills\verify-campus-resource-platform\scripts\cleanup.ps1" `
  -StatePath $state
& ".\.codex\skills\verify-campus-resource-platform\scripts\fixture-business-recover.ps1" `
  -StatePath $state
```

Business deletion is a separate operation with two explicit switches:

```powershell
& ".\.codex\skills\verify-campus-resource-platform\scripts\fixture-business-finalize.ps1" `
  -StatePath $state `
  -AllowDatabaseWrites `
  -AllowBusinessDataDeletion
```

The finalizer requires all services to be stopped. It deletes exact inventoried business IDs and the Fixture in one transaction, then preserves append-only audit rows. If inventory changed, foreign references exist, commands could still run because services are active, or the manifest is damaged, it fails closed and keeps recovery evidence.

## WP-03 command lifecycle contract

`RepairTicket` keeps the existing `pendingAction` field and adds an optional `command` object:

```ts
command?: {
  operation: 'START' | 'ACCEPT' | 'NOTIFY'
  status: 'PENDING' | 'RETRYABLE' | 'UNCERTAIN' | 'SUCCEEDED' | 'REJECTED' | 'NEEDS_REVIEW'
  errorCode: string | null
  lastAttemptAt: string | null
  nextRetryAt: string | null
  retryable: boolean
  needsReview: boolean
  canRetry: boolean
}
```

`pendingAction` remains the coarse operation lock for `START`/`ACCEPT`. It stays set for `PENDING`, `RETRYABLE`, `UNCERTAIN`, and `NEEDS_REVIEW`; `NOTIFY` never enters `pendingAction`. The browser must not infer success from a cleared `pendingAction`. Success requires the expected business state: `START` must reach at least `IN_PROGRESS`, and `ACCEPT` must reach `CLOSED`.

`canRetry` is calculated for the current authenticated viewer. It is true only when that user is actually allowed to execute the recheck: assigned technician with room-scoped `REPAIR_WORK` for `START`, original reporter for `ACCEPT`, and room-scoped `REPAIR_DISPATCH` for `NOTIFY`. It is display guidance, not authorization; the review endpoint always checks permission again.

`nextRetryAt` is non-null only in an automatic-retry state (`PENDING`, `RETRYABLE`, or `UNCERTAIN`). `SUCCEEDED`, `REJECTED`, and `NEEDS_REVIEW` return `null`. The browser checks both `retryable` and `nextRetryAt` before rendering a retry time.

Dispatchers receive a separate `notificationCommand` field for the `NOTIFY` operation. It is never merged into `command`, `pendingAction`, or core work-order action visibility. Other roles receive no `notificationCommand`. A notification `NEEDS_REVIEW` remains visible and recoverable after the work order is `CLOSED`.

The UI meaning is fixed:

| Command status | Browser behavior |
|---|---|
| `PENDING` | Show synchronization in progress. |
| `RETRYABLE` | Show a temporary dependency problem and automatic retry. |
| `UNCERTAIN` | Show an unconfirmed result and keep conflicting actions blocked. |
| `NEEDS_REVIEW` | Stop automatic polling, keep conflicting actions blocked, and show the guarded recheck action. |
| `REJECTED` | Show an explicit failure, never success. The normal operation may be requested again only through the server-side safe reuse rule. |
| `SUCCEEDED` | The server has accepted the command; the ticket business state still supplies the user-visible success evidence. |

A rejected command response uses the safe command error shape:

```json
{
  "code": "COMMAND_NEEDS_REVIEW",
  "message": "操作结果需要重新核验，系统已暂停自动重试，相关业务仍保持限制。",
  "operation": "START",
  "status": "NEEDS_REVIEW",
  "retryable": false,
  "needsReview": true,
  "nextRetryAt": null
}
```

This shape never exposes a downstream stack, internal service token, or authentication detail. The guarded recheck endpoint is:

```http
POST /api/repairs/{ticketId}/commands/{START|ACCEPT|NOTIFY}/review
```

Only the original operation owner can request a recheck: the assigned technician for `START`, the reporter for `ACCEPT`, and a room-scoped dispatcher for `NOTIFY`. A recheck only requeues real receipt/idempotency verification. The HTTP response is not proof of success; the browser must reload the ticket and wait for the real business state.

The existing polling rules stay in force: `workers=1`, `retries=0`, the 3/5/10/20/30 second browser backoff, singleflight, the five-minute window, manual refresh, and unmount cleanup. `NEEDS_REVIEW` is intentionally outside automatic polling.

WP-02c uses the explicit `e2e/specs/repair-failure-contracts.spec.ts` suite and requires a clean run-owned fixture. `fault-proxy.ps1 -Action Enable` refuses to start if the fixture room or accounts already contain repair orders, holds, applications, reservations, or notifications. Run WP-02c on its own cold-started Fixture before normal/WP-02b tests, then finalize that run. Do not reuse the same room across WP-02c, WP-02b, and normal E2E in one run.

For WP-02c lost-response verification, use a minimal test-only proxy in front of M1/M2. Do not add a production fault switch and do not replace browser tests with HTTP smoke. The proxy scenarios are:

1. Let `PUT .../repairs/{ticket}` reach M1, then drop the successful response.
2. Let `PUT .../repairs/{ticket}/release` reach M1, then drop the successful response.
3. Let M2 enqueue notifications, then drop the successful response.
4. Keep a request blocked until its read timeout expires.
5. Return a malformed successful body without changing the downstream effect.

Headed acceptance must observe the pending text, blocked conflicting buttons, unknown/review messaging, manual recheck, automatic recovery, and final `IN_PROGRESS` or `CLOSED` state. Preserve only sanitized evidence.

## Windows fault recovery

Fault recovery is excluded from default discovery and Linux CI. It is supported only on the Windows verification host with a live isolated stack and Fixture:

```powershell
$state = & ".\.codex\skills\verify-campus-resource-platform\scripts\find-state.ps1"
$runId = (Get-Content "$state.fixture.json" -Raw | ConvertFrom-Json).runId

$env:CAMPUS_ENABLE_FAULT_E2E = 'true'
$env:CAMPUS_FAULT_INJECTION = 'true'
$env:CAMPUS_ALLOW_DB_WRITES = 'true'
$env:CAMPUS_FAULT_STATE_PATH = $state
$env:CAMPUS_FAULT_EXPECTED_RUN_ID = $runId
$env:CAMPUS_FIXTURE_MANIFEST = "$state.fixture.json"
$env:CAMPUS_DEMO_PASSWORD = (Get-Content ".env.local" |
  Where-Object { $_ -match '^CAMPUS_DEMO_PASSWORD=' } |
  ForEach-Object { ($_ -split '=', 2)[1] })

Push-Location frontend
try {
  npm.cmd run test:e2e -- e2e/specs/repair-recovery.spec.ts `
    --reporter=line --workers=1 --retries=0
} finally {
  Pop-Location
}
```

The spec stops and restarts only the owned `seat` process from the active state. `fault-seat.ps1` requires the expected runId, verifies process and Fixture ownership, and limits read-only business inspection to the run-owned room/accounts. `Start` additionally requires `-AllowDatabaseWrites`, which the wrapper passes only when `CAMPUS_ALLOW_DB_WRITES=true`.

After the fault test, clear all `CAMPUS_*FAULT*` and `CAMPUS_ALLOW_DB_WRITES` variables, run business inventory, Finalize, and Cleanup using the normal commands above. If a restart fails, preserve `state.json` and use `cleanup.ps1`; do not kill by PID or port.

## Linux GitHub Actions

The CI browser URL remains `http://127.0.0.1:5176`. GitHub Actions maps that host port to the existing Compose `web` service, which serves the production frontend build through Nginx and proxies `/api` to the four Spring services.

`deploy/ci-fixture.py` creates eight run-specific accounts plus one building, room, and two seats in the run's isolated PostgreSQL container. Its manifest uses `db:5432/campus`; `fixture.ts` accepts that target only when `CI=true`. Windows continues to require `127.0.0.1:5432/campus_smoke`.

The E2E job runs the locked `@playwright/test` version with Chromium, `workers=1`, and `retries=0`. Authentication and repair tests keep trace capture disabled, and CI uses the line reporter so no HTML report is generated.

Cleanup runs `docker compose down -v --remove-orphans` for the unique project on success, failure, and cancellation. No global Docker prune is used.

## Trace and authentication artifact safety

Treat every Playwright artifact as potentially sensitive.

- `trace.zip` can contain a plaintext password request body from `POST /api/login`.
- Traces can contain Cookie and Set-Cookie values and CSRF tokens.
- HTML reports and screenshots can contain authenticated page content.
- Use only disposable, isolated test credentials.
- Do not commit or share an unsanitized trace or HTML report.
- Revoke test sessions after the run and rotate a test password when exposure is possible.

Install Chromium for a new environment with the project-local Playwright package:

```powershell
npx playwright install chromium
```
