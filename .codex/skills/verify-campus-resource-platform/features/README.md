# Campus resource platform verification feature map

This map is the maintained source for user-visible verification of the current M3 implementation. Read the relevant feature file before driving the app.

## Baseline preconditions

- Launch through `scripts/launch.ps1`; reuse the existing smoke stack with `-ReuseCurrent` or start a complete isolated stack.
- Use `campus_smoke` only. The daily `campus` database is never a verification target.
- Use Vite at `127.0.0.1:5176`, the gateway at `127.0.0.1:18171`, and Mailpit at `127.0.0.1:8125`.
- Use Playwright CLI with Chromium and named role sessions.
- Run `doctor.ps1` before a drive. If it is not ready, report the blocker and do not substitute a different database.
- Create a new evidence directory with `new-evidence.ps1` and preserve it after cleanup.

## Driving conventions

- Start every recipe from the state described in its file.
- Use accessible names and fresh snapshots rather than coordinates.
- A browser action must be followed by a page or API observation and, where applicable, a database or Mailpit observation.
- Keep credentials, cookies, CSRF values, and internal tokens out of snapshots and reports.
- If a precondition is unavailable, record the failed journey and its reason in the feature's Gotchas; do not weaken the assertion.

## Features

- [Normal repair](./normal-repair.md) covers report, dispatch, start, complete, return, complete again, accept, and close.
- [Roles and reassignment](./roles-and-reassignment.md) covers role navigation, assignment visibility, and reassignment.
- [Multi-ticket repair blocks](./multi-ticket-blocks.md) covers two tickets in one room and independent release.
- [Pending recovery](./pending-recovery.md) covers M1 outage, read timeout, acceptance recovery, and approval outage.
- [Production build](./production-build.md) covers the generated `frontend/dist` with a same-origin API proxy.
