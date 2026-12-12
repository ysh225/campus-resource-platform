# Roles and reassignment

The visible workbench and repair actions must follow the authenticated role and current assignment, including dispatcher reassignment and the old technician losing access.

## Sub-features

- ROLE-01 Student navigation is limited to the student workbench and repair entry.
- ROLE-02 Dispatcher can view, assign, and reassign without accepting or completing work.
- ROLE-03 Only the assigned technician can start and complete.
- ROLE-04 The original technician loses the active work item after reassignment.
- ROLE-05 The new technician gains the active work item.

## How to get to it (user POV)

1. Sign in as `student2` and open `物业报修`; verify the page says `暂无工单` or only its own records.
2. Sign in as `dispatcher` and verify `物业报修` is the only workbench entry for this role.
3. Sign in as `tech1` and verify `开始维修` is visible only on a ticket assigned to `tech1`.
4. In `dispatcher`, use `改派人员` and select `tech2`.
5. Refresh `tech1` and `tech2`; verify the old role no longer sees the active ticket and the new role sees it.

## Driving it with Playwright CLI

Preconditions: an active ticket assigned to `tech1`, with `tech2` available as an alternative.

- Open named sessions with `-s=student2`, `-s=dispatcher`, `-s=tech1`, and `-s=tech2`.
- Use `snapshot` after login and record each navigation bar.
- In the dispatcher session, click `改派人员`, choose `tech2`, and click `确认派单`.
- Click `刷新工单` in both technician sessions and capture their snapshots.
- Confirm `tech1` does not expose the active ticket and `tech2` exposes the action required by its state.

## Gotchas

- Do not infer cookie isolation from different session names; verify that each page displays a distinct account.
- The test accounts may have permission changes persisted in the smoke database from previous runs.
- A closed ticket may remain visible as history; the assertion is about active operations, not historical visibility.
