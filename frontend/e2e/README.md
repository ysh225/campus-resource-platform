# Playwright Test infrastructure

This directory contains the project-local Playwright Test setup. It does not contain business E2E specifications yet.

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

Business E2E specifications are owned by the next implementation phase. This setup only provides the stable runner and configuration.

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
