# Playwright Test infrastructure

This directory contains the project-local Playwright Test setup and formal authentication E2E specifications (`WP-02a-1A` / `WP-02a-1B`).

## Specifications

- `e2e/specs/auth.spec.ts`: formal Chromium authentication, session persistence, BrowserContext isolation, role visibility, and CSRF/Cookie contract tests (`AUTH-01` through `AUTH-07`).
- `e2e/auth.ts`: sanitized login/logout UI helpers (entering passwords via `locator.evaluate` so Playwright HTML reports never record plaintext passwords in step titles) and console/network diagnostics.
- `e2e/fixture.ts`: strict loader for the Verification Skill's `READY` fixture manifest.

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

Business workflow E2E specifications (M3 repair tickets, approvals, reservations) belong to `WP-02a-3`. Authentication specifications (`e2e/specs/auth.spec.ts`) explicitly disable Playwright trace capture (`test.use({ trace: 'off' })`) so plaintext passwords, Session Cookies, and CSRF tokens are never written to `trace.zip`.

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

Available roles are `reporterA`, `reporterB`, `dispatcher`, `technicianA`, `technicianB`, and `admin`. Use `manifest.room.id` and `manifest.room.seatIds`; do not infer ownership from a name prefix.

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
