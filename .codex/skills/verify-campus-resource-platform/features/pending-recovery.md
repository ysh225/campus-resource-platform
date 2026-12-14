# Pending recovery

When M1 is unavailable or slow, M3 must record the intent, show a pending state, prevent conflicting actions, and converge after the dependency recovers. When M2 is unavailable, M3 operations must remain usable and delayed notices must later appear.

## Sub-features

- REC-01 M1 completely offline during start returns 503 and changes the page to `正在同步开工`.
- REC-02 A pending start survives reload and disables illegal follow-up actions.
- REC-03 M1 read timeout does not duplicate the request.
- REC-04 M1 offline during acceptance shows `正在同步验收` and retains rating/evaluation.
- REC-05 M1 recovery requires a visible refresh or bounded automatic convergence.
- REC-06 M2 offline does not block start, complete, or accept.
- REC-07 M2 recovery sends the delayed affected-application notices.

## How to get to it (user POV)

1. Prepare an assigned ticket in the isolated smoke stack.
2. Stop only the recorded seat service process and click `开始维修` in the `tech1` page.
3. Observe the 503 response, `operation registered` alert, and pending status.
4. Refresh the page and verify the pending state remains.
5. Restore seat and observe how the page reaches the actual state.
6. Repeat for acceptance with a ticket in `待验收`.
7. For M2, stop only approval, run the M3 flow, restore approval, and inspect Mailpit.

## Driving it with Playwright CLI

Preconditions: isolated smoke stack, a trusted schema version 2 run manifest, fixed demo time, Mailpit, and a test ticket prepared by the feature setup. Fault injection must use only verified service process identities.

- Snapshot the `tech1` page before the action.
- Stop the seat PID recorded by the launch manifest; verify `8092` is closed.
- Click the ticket action and capture the immediate disabled state, Network 503, and result snapshot.
- Reload and capture the pending snapshot.
- Restart the recorded service, wait for readiness, and capture the before/after page state.
- For a read-timeout case, use only the verification timeout helper and restore the repair service URL afterward.

## Gotchas

- Never stop services by process name or port. Use the verified PID, UTC start time, executable path, and ownership marker from the current launch manifest.
- Do not confuse a 409 from the internal service with a recoverable outage; the long-pending defect is addressed in the next implementation scope, not silently accepted.
- A page does not automatically poll pendingAction in the current baseline; record manual refresh versus automatic convergence explicitly.
- Do not use `campus` for fault injection.
