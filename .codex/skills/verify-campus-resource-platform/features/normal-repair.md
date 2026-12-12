# Normal repair

Users can report a classroom fault, receive a BX reference, have a dispatcher assign a technician, let the technician complete the work, return it for rework, complete it again, and accept it with a score.

## Sub-features

- RPT-01 Create a repair from a classroom and description.
- RPT-02 Show the BX reference, current state, and processing timeline.
- RPT-03 Dispatch to tech1.
- RPT-04 Start work and retain the classroom block through completion and rework.
- RPT-05 Return for repair with a reason.
- RPT-06 Complete again and accept with rating and optional evaluation.
- RPT-07 Close the ticket and release only its own classroom block.

## How to get to it (user POV)

1. Sign in as `student1`, open `物业报修`, click `新建报修`, choose a classroom, enter a description, and click `提交报修`.
2. In a separate `dispatcher` session, open `物业报修`, find the new ticket, click `指派维修人员`, select `tech1`, and click `确认派单`.
3. In a separate `tech1` session, open the ticket, click `开始维修`, then `登记完工`.
4. Back in `student1`, click `退回返修` and enter a reason.
5. In `tech1`, click `登记完工` again, enter the completion note, and submit.
6. In `student1`, click `验收通过`, select a score from 1 to 5, optionally add an evaluation, and click `确认验收`.

## Driving it with Playwright CLI

Preconditions: the smoke stack and Vite are ready; `student1`, `dispatcher`, and `tech1` use the same isolated `campus_smoke` database.

- Open the student page:
  `cmd /c playwright-cli.cmd -s=student1 open http://127.0.0.1:5176 --browser=chromium --headed`
- Snapshot and login with the password read from `.env.local` without echoing it.
- Click `物业报修`, `新建报修`, choose a classroom, fill `故障描述`, and click `提交报修`.
- Capture the result snapshot and the `POST /api/repairs` 201 response.
- In `dispatcher`, find the new ticket and use `指派维修人员` then `确认派单`; capture the assign POST and resulting snapshot.
- In `tech1`, use `开始维修`, capture the start response and the `维修中` snapshot, then use `登记完工`.
- In `student1`, use `退回返修` and `确认退回`; capture the returned state.
- In `tech1`, use `登记完工` again and capture `待验收`.
- In `student1`, use `验收通过`, select `5 分`, optionally fill `验收评价（选填）`, and click `确认验收`.

## Gotchas

- The Vite page is a single workbench app. Use navigation buttons rather than assuming separate URLs.
- `新建报修` may retain a previous room selection; explicitly select the intended room.
- A BX reference is inside the collapsible `处理记录`; open it if the result needs to be cited.
- The classroom block remains active through `待验收` and `退回返修`.
- Do not accept the first screenshot alone; verify the API transition and the final database row.
