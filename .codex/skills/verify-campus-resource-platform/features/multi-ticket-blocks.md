# Multi-ticket repair blocks

Two open repair tickets for the same classroom must remain independently blocked. Accepting one ticket must not release the other ticket's block or an existing M2 room hold.

## Sub-features

- MTB-01 Create two tickets for the same classroom.
- MTB-02 Assign and start both tickets.
- MTB-03 Accept only the first ticket.
- MTB-04 Observe that the second ticket's block remains active.
- MTB-05 Accept the second ticket and observe only that ticket release.
- MTB-06 Observe an M2 `JS` hold remains separate.

## How to get to it (user POV)

1. As `student1`, create two repairs with distinct descriptions in the same classroom.
2. As `dispatcher`, assign both to `tech1`.
3. As `tech1`, start and complete both.
4. As `student1`, accept the first ticket.
5. Open `座位预约`, select the classroom, and verify the room remains unavailable while the second ticket is open.
6. As `ops`, open `预约运营`, select the classroom and seat, and use `查询占用来源`.
7. Accept the second ticket and query the source again.

## Driving it with Playwright CLI

Preconditions: fixed demo date and isolated `campus_smoke`; a room with one seat is available; no unrelated blockade on that room.

- Use `student1` to submit two tickets with distinct descriptions.
- Use `dispatcher` to assign both.
- Use `tech1` to start and complete both.
- Use `student1` to accept `多工单维修封锁 A` first; capture the card and Network response.
- Use `ops` to select the same room and seat, click `查询占用来源`, and capture the source table.
- Use `student1` to accept the second ticket, then repeat the ops source query.

## Gotchas

- The room may also have an M2 `JS` hold; assert that its `released_at` remains empty.
- Do not equate “room absent from search” with “the first ticket was released.” The second block or M2 hold can keep it unavailable.
- The card title can repeat the room name; identify the ticket by description before using a snapshot reference.
