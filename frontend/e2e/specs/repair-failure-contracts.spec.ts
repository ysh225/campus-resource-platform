import { expect, test } from '@playwright/test'
import {
  attachSanitizedDiagnostics,
  loginViaUi,
  type SanitizedDiagnostics,
} from '../auth'
import { recordBusinessObservation } from '../business'
import {
  addFaultRule,
  clearFaultEvents,
  clearFaultRules,
  disableRepairFaultProxy,
  enableRepairFaultProxy,
  getFaultEvents,
  inspectRepairCommandDb,
  type FaultProxyHandle,
} from '../fault-proxy'
import { fixtureAccount, type CampusFixtureManifest } from '../fixture'
import {
  acceptRepairViaUi,
  apiPostWithCsrf,
  assignRepairViaUi,
  closeRoleSession,
  completeRepairViaUi,
  createRepairViaUi,
  loadReadyManifest,
  openRepairDesk,
  openRoleSession,
  refreshRepairDesk,
  startRepairViaUi,
  ticketCardByReference,
  type RepairTicketView,
} from '../repair-helpers'

interface RoomClockView {
  date: string
  hour: number
  fixed: boolean
}

interface SeatView {
  id: string
  roomId: string
  label: string
}

interface ReservationView {
  id: string
  reference: string
  status: string
  seatId: string
  repairReference: string | null
}

interface RoomApplicationView {
  id: string
  reference: string
  status: string
}

test.use({ trace: 'off' })

test.describe('WP-02c Cross-Service Failure Contracts & Proxy Response-Loss E2E', () => {
  test.setTimeout(300_000)

  let manifest: CampusFixtureManifest
  let proxy: FaultProxyHandle | null = null

  test.beforeAll(() => {
    manifest = loadReadyManifest()
    proxy = enableRepairFaultProxy(manifest)
    expect(proxy.ready).toBe(true)
    expect(proxy.seatProxyPort).toBe(18192)
    expect(proxy.approvalProxyPort).toBe(18193)
  })

  test.afterAll(() => {
    if (proxy) {
      disableRepairFaultProxy(manifest)
      proxy = null
    }
  })

  test('FC-01, FC-02, FC-03: real downstream commit with lost HTTP replies for START, NOTIFY, and ACCEPT recovers without duplicates', async ({
    browser,
  }) => {
    expect(proxy).not.toBeNull()
    const handle = proxy!
    await clearFaultRules(handle)
    await clearFaultEvents(handle)

    const reporterA = await openRoleSession(
      browser,
      'reporterA',
      new Map(),
    )
    const dispatcher = await openRoleSession(browser, 'dispatcher')
    const deptReviewer = await openRoleSession(browser, 'deptReviewer')
    const venueReviewer = await openRoleSession(browser, 'venueReviewer')

    const techContext = await browser.newContext()
    const techPage = await techContext.newPage()
    const techDiagnostics: SanitizedDiagnostics = attachSanitizedDiagnostics(
      techPage,
      new Map([['/api/me', new Set([401])]]),
    )

    // Dedicated reporterA context for ACCEPT lost-reply so expected 503 is verified cleanly.
    const acceptContext = await browser.newContext()
    const acceptPage = await acceptContext.newPage()
    const acceptDiagnostics: SanitizedDiagnostics = attachSanitizedDiagnostics(
      acceptPage,
      new Map([['/api/me', new Set([401])]]),
    )

    const techAName = fixtureAccount(manifest, 'technicianA').username

    try {
      await techPage.goto('/')
      await loginViaUi(techPage, 'technicianA')
      await acceptPage.goto('/')
      await loginViaUi(acceptPage, 'reporterA')

      // Arrange: live M1 reservation + live M2 approved room application in the fixture room.
      const clockRes = await reporterA.page.request.get('/api/rooms/time')
      expect(clockRes.status()).toBe(200)
      const clock = (await clockRes.json()) as RoomClockView
      expect(clock.fixed).toBe(true)

      const bookingStart = clock.hour
      const seatsRes = await reporterA.page.request.get(
        `/api/seats?date=${clock.date}&startHour=${bookingStart}&endHour=${bookingStart + 1}&roomId=${encodeURIComponent(manifest.room.id)}`,
      )
      expect(seatsRes.status()).toBe(200)
      const seats = (await seatsRes.json()) as SeatView[]
      expect(seats.length).toBeGreaterThanOrEqual(2)

      const bookingRes = await apiPostWithCsrf<ReservationView>(
        reporterA.page,
        '/api/reservations',
        {
          seatId: seats[0].id,
          date: clock.date,
          startHour: bookingStart,
          endHour: bookingStart + 1,
        },
      )
      expect(bookingRes.status).toBe(201)
      const reservation = bookingRes.body!
      recordBusinessObservation({
        kind: 'reservation',
        id: reservation.id,
        reference: reservation.reference,
        label: 'wp02c-fc01-affected-reservation',
      })

      const appStartHour = clock.hour + 3
      const appRes = await apiPostWithCsrf<RoomApplicationView>(
        reporterA.page,
        '/api/room-applications',
        {
          roomId: manifest.room.id,
          date: clock.date,
          startHour: appStartHour,
          endHour: appStartHour + 1,
          purpose: `WP-02c NOTIFY 响应丢失验证 ${manifest.runId.slice(0, 8)}`,
        },
      )
      expect(appRes.status).toBe(201)
      const application = appRes.body!
      recordBusinessObservation({
        kind: 'roomApplication',
        id: application.id,
        reference: application.reference,
        label: 'wp02c-fc03-affected-application',
      })

      const deptApprove = await apiPostWithCsrf<RoomApplicationView>(
        deptReviewer.page,
        `/api/room-applications/${application.id}/decisions`,
        { decision: 'APPROVE', reason: '院系审批通过' },
      )
      expect(deptApprove.status).toBe(200)
      expect(deptApprove.body?.status).toBe('VENUE_PENDING')

      const venueApprove = await apiPostWithCsrf<RoomApplicationView>(
        venueReviewer.page,
        `/api/room-applications/${application.id}/decisions`,
        { decision: 'APPROVE', reason: '场地终审通过' },
      )
      expect(venueApprove.status).toBe(200)
      expect(venueApprove.body?.status).toBe('APPROVED')

      // Create two tickets in the same fixture room: ticket1 (faulted) + ticket2 (independent peer block).
      const ticket1 = await createRepairViaUi(
        reporterA.page,
        manifest,
        `WP-02c FC-01/02/03 响应丢失验证 ${manifest.runId.slice(0, 8)}`,
        'wp02c-fc01-primary-ticket',
      )
      const ticket2 = await createRepairViaUi(
        reporterA.page,
        manifest,
        `WP-02c 同教室并行工单 ${manifest.runId.slice(0, 8)}`,
        'wp02c-fc02-peer-ticket',
      )
      await assignRepairViaUi(dispatcher.page, ticket1, techAName)
      await assignRepairViaUi(dispatcher.page, ticket2, techAName)

      // Inject 1-hit drop_after_commit for ticket1 START (M1) AND ticket1 NOTIFY (M2).
      await addFaultRule(handle, {
        id: 'fc01-start-drop',
        target: 'seat',
        method: 'PUT',
        pathIncludes: ticket1.id,
        pathEndsWith: `/${ticket1.id}`,
        mode: 'drop_after_commit',
        maxHits: 1,
      })
      await addFaultRule(handle, {
        id: 'fc03-notify-drop',
        target: 'approval',
        method: 'PUT',
        pathIncludes: `/internal/approval/repair-notices/${ticket1.id}`,
        mode: 'drop_after_commit',
        maxHits: 1,
      })

      await openRepairDesk(techPage)
      await refreshRepairDesk(techPage)
      const card1Tech = ticketCardByReference(techPage, ticket1.reference)
      await expect(card1Tech).toBeVisible()

      // FC-01: Technician clicks Start via real UI while proxy drops M1's committed 200 OK reply.
      await card1Tech.getByRole('button', { name: '开始维修' }).click()
      const startPostPromise = techPage.waitForResponse(
        (res) =>
          res.request().method() === 'POST' &&
          new URL(res.url()).pathname === `/api/repairs/${ticket1.id}/start`,
      )
      await card1Tech.getByRole('button', { name: '确认开工' }).click()
      const startRes = await startPostPromise
      const startBody = (await startRes.json().catch(() => null)) as {
        code?: string
        status?: string
        needsReview?: boolean
      } | null

      expect(startRes.status()).toBe(503)
      expect(startBody?.code).toBe('COMMAND_OUTCOME_PENDING')
      expect(startBody?.status).toBe('UNCERTAIN')
      expect(startBody?.needsReview).toBe(false)

      // Capture immediate in-memory API view (<20ms, before 2s retry) proving ASSIGNED + UNCERTAIN + locked actions.
      const immediateStartList = await techPage.request.get('/api/repairs')
      expect(immediateStartList.status()).toBe(200)
      const immediateStartTicket = ((await immediateStartList.json()) as (RepairTicketView & {
        command?: { operation: string; status: string; errorCode: string | null } | null
      })[]).find((t) => t.id === ticket1.id)
      console.log(
        `[WP02c-FC01-IMMEDIATE-API] ${JSON.stringify({
          status: immediateStartTicket?.status,
          pendingAction: immediateStartTicket?.pendingAction,
          canStart: immediateStartTicket?.canStart,
          canComplete: immediateStartTicket?.canComplete,
          command: immediateStartTicket?.command,
        })}`,
      )
      expect(immediateStartTicket?.status).toBe('ASSIGNED')
      expect(immediateStartTicket?.pendingAction).toBe('START')
      expect(immediateStartTicket?.command?.status).toBe('UNCERTAIN')
      expect(immediateStartTicket?.canStart).toBe(false)
      expect(immediateStartTicket?.canComplete).toBe(false)

      // Prove M1 actually returned 200 OK before proxy dropped the reply.
      const startEvents = await getFaultEvents(handle)
      const startDropEvent = startEvents.find((e) => e.ruleId === 'fc01-start-drop')
      expect(startDropEvent).toBeDefined()
      expect(startDropEvent?.upstreamStatus).toBe(200)
      expect(startDropEvent?.action).toBe('dropped_after_commit')

      // Immediately inspect DB: M1 already committed block, cancelled the reservation & captured affectedApplicationIds.
      const dbDuringStartLoss = inspectRepairCommandDb(manifest, ticket1.id)
      console.log(`[WP02c-FC01-DURING] ${JSON.stringify(dbDuringStartLoss)}`)
      expect(dbDuringStartLoss.repairBlockCount).toBe(1)
      expect(dbDuringStartLoss.repairBlockRoomId).toBe(manifest.room.id)
      expect(dbDuringStartLoss.repairBlockReleased).toBe(false)
      expect(dbDuringStartLoss.cancelledReservationCount).toBe(1)
      expect(dbDuringStartLoss.affectedApplicationIds).toContain(application.id)
      const startCmdDuring = dbDuringStartLoss.commands.find((c) => c.operation === 'START')
      expect(startCmdDuring).toBeDefined()
      expect(startCmdDuring?.everUncertain).toBe(true)

      // Wait WITHOUT manual refresh for M3 worker replay + Receipt confirmation + UI auto-poll convergence!
      await expect(card1Tech).toContainText('维修中', { timeout: 30_000 })
      await expect(card1Tech).not.toContainText('结果未确认', { timeout: 5_000 })
      await expect(card1Tech.getByRole('button', { name: '登记完工' })).toBeVisible({ timeout: 5_000 })

      const dbAfterStartRecover = inspectRepairCommandDb(manifest, ticket1.id)
      console.log(`[WP02c-FC01-RECOVERED] ${JSON.stringify(dbAfterStartRecover)}`)
      expect(dbAfterStartRecover.orderStatus).toBe('IN_PROGRESS')
      expect(dbAfterStartRecover.stepActions).toEqual(['REPORTED', 'ASSIGNED', 'STARTED'])
      expect(dbAfterStartRecover.repairBlockCount).toBe(1)
      expect(dbAfterStartRecover.cancelledReservationCount).toBe(1)
      const startCmdRecovered = dbAfterStartRecover.commands.find((c) => c.operation === 'START')
      expect(startCmdRecovered?.status).toBe('SUCCEEDED')
      expect(startCmdRecovered?.completed).toBe(true)
      expect(startCmdRecovered?.everUncertain).toBe(true)
      expect(startCmdRecovered?.attemptCount).toBeGreaterThanOrEqual(2)

      // Verify M1 reservation cancellation belongs specifically to ticket1 without violation.
      const reservationsRes = await reporterA.page.request.get('/api/reservations')
      expect(reservationsRes.status()).toBe(200)
      const affectedBooking = ((await reservationsRes.json()) as ReservationView[]).find(
        (item) => item.id === reservation.id,
      )
      expect(affectedBooking?.status).toBe('CANCELLED_REPAIR')
      expect(affectedBooking?.repairReference).toBe(ticket1.reference)

      // Start peer ticket2 cleanly now so it holds a second independent M1 repair block when ticket1 accepts in FC-02.
      const started2 = await startRepairViaUi(techPage, ticket2)
      expect(started2.status).toBe('IN_PROGRESS')
      const peerDb = inspectRepairCommandDb(manifest, ticket2.id)
      expect(peerDb.repairBlockCount).toBe(1)

      // FC-03: Verify NOTIFY hit M2 (204 committed), reply was dropped, and NOTIFY recovered with zero duplicate recipient rows!
      await expect
        .poll(
          () => {
            const snap = inspectRepairCommandDb(manifest, ticket1.id)
            const notifyCmd = snap.commands.find((c) => c.operation === 'NOTIFY')
            return notifyCmd?.status ?? null
          },
          { timeout: 30_000, intervals: [500] },
        )
        .toBe('SUCCEEDED')

      const notifyEvents = await getFaultEvents(handle)
      const notifyDropEvent = notifyEvents.find((e) => e.ruleId === 'fc03-notify-drop')
      expect(notifyDropEvent).toBeDefined()
      expect(notifyDropEvent?.upstreamStatus).toBe(204)
      expect(notifyDropEvent?.action).toBe('dropped_after_commit')

      const dbAfterNotify = inspectRepairCommandDb(manifest, ticket1.id)
      console.log(`[WP02c-FC03-NOTIFY] ${JSON.stringify(dbAfterNotify)}`)
      const notifyCmd = dbAfterNotify.commands.find((c) => c.operation === 'NOTIFY')
      expect(notifyCmd?.status).toBe('SUCCEEDED')
      expect(notifyCmd?.everUncertain).toBe(true)
      expect(notifyCmd?.attemptCount).toBeGreaterThanOrEqual(2)
      expect(dbAfterNotify.notifyOutboxCount).toBeGreaterThanOrEqual(2)
      expect(dbAfterNotify.notifyOutboxCount).toBe(dbAfterNotify.notifyOutboxDistinctPairs)

      // FC-02: Complete ticket1, then inject 1-hit drop_after_commit for ACCEPT release on M1!
      await completeRepairViaUi(techPage, ticket1, 'WP-02c FC-02 完工准备验收')

      await addFaultRule(handle, {
        id: 'fc02-accept-drop',
        target: 'seat',
        method: 'PUT',
        pathIncludes: ticket1.id,
        pathEndsWith: '/release',
        mode: 'drop_after_commit',
        maxHits: 1,
      })

      await openRepairDesk(acceptPage)
      await refreshRepairDesk(acceptPage)
      const card1Accept = ticketCardByReference(acceptPage, ticket1.reference)
      await expect(card1Accept).toBeVisible()

      await card1Accept.getByRole('button', { name: '验收通过' }).click()
      await card1Accept.getByLabel(/^验收评分/).selectOption('5')
      await card1Accept.getByLabel(/^验收评价（选填）/).fill('WP-02c FC-02 响应丢失验收')

      const acceptPostPromise = acceptPage.waitForResponse(
        (res) =>
          res.request().method() === 'POST' &&
          new URL(res.url()).pathname === `/api/repairs/${ticket1.id}/accept`,
      )
      await card1Accept.getByRole('button', { name: '确认验收' }).click()
      const acceptRes = await acceptPostPromise
      const acceptBody = (await acceptRes.json().catch(() => null)) as {
        code?: string
        status?: string
      } | null

      expect(acceptRes.status()).toBe(503)
      expect(acceptBody?.code).toBe('COMMAND_OUTCOME_PENDING')
      expect(acceptBody?.status).toBe('UNCERTAIN')

      const immediateAcceptList = await acceptPage.request.get('/api/repairs')
      expect(immediateAcceptList.status()).toBe(200)
      const immediateAcceptTicket = ((await immediateAcceptList.json()) as (RepairTicketView & {
        command?: { operation: string; status: string; errorCode: string | null } | null
      })[]).find((t) => t.id === ticket1.id)
      console.log(
        `[WP02c-FC02-IMMEDIATE-API] ${JSON.stringify({
          status: immediateAcceptTicket?.status,
          pendingAction: immediateAcceptTicket?.pendingAction,
          canAccept: immediateAcceptTicket?.canAccept,
          command: immediateAcceptTicket?.command,
        })}`,
      )
      expect(immediateAcceptTicket?.status).toBe('AWAITING_ACCEPTANCE')
      expect(immediateAcceptTicket?.pendingAction).toBe('ACCEPT')
      expect(immediateAcceptTicket?.command?.status).toBe('UNCERTAIN')
      expect(immediateAcceptTicket?.canAccept).toBe(false)

      const acceptEvents = await getFaultEvents(handle)
      const acceptDropEvent = acceptEvents.find((e) => e.ruleId === 'fc02-accept-drop')
      expect(acceptDropEvent).toBeDefined()
      expect(acceptDropEvent?.upstreamStatus).toBe(204)
      expect(acceptDropEvent?.action).toBe('dropped_after_commit')

      const dbDuringAcceptLoss = inspectRepairCommandDb(manifest, ticket1.id)
      console.log(`[WP02c-FC02-DURING] ${JSON.stringify(dbDuringAcceptLoss)}`)
      expect(dbDuringAcceptLoss.repairBlockReleased).toBe(true)
      expect(dbDuringAcceptLoss.fencingActive).toBe(true)
      const acceptCmdDuring = dbDuringAcceptLoss.commands.find((c) => c.operation === 'ACCEPT')
      expect(acceptCmdDuring?.everUncertain).toBe(true)

      // Wait WITHOUT manual refresh for M3 Receipt confirmation + UI auto-poll convergence to CLOSED!
      await expect(card1Accept).toContainText('已关闭', { timeout: 30_000 })
      await expect(card1Accept).not.toContainText('结果未确认', { timeout: 5_000 })

      const dbAfterAcceptRecover = inspectRepairCommandDb(manifest, ticket1.id)
      console.log(`[WP02c-FC02-RECOVERED] ${JSON.stringify(dbAfterAcceptRecover)}`)
      expect(dbAfterAcceptRecover.orderStatus).toBe('CLOSED')
      expect(dbAfterAcceptRecover.stepActions).toEqual([
        'REPORTED',
        'ASSIGNED',
        'STARTED',
        'COMPLETED',
        'ACCEPTED',
      ])
      const acceptCmdRecovered = dbAfterAcceptRecover.commands.find((c) => c.operation === 'ACCEPT')
      expect(acceptCmdRecovered?.status).toBe('SUCCEEDED')
      expect(acceptCmdRecovered?.attemptCount).toBeGreaterThanOrEqual(2)

      // Peer ticket2 STILL holds its independent block in the same room -> free hour remains unbookable!
      const freeHour = clock.hour + 1
      const stillBlockedRes = await reporterA.page.request.get(
        `/api/seats?date=${clock.date}&startHour=${freeHour}&endHour=${freeHour + 1}&roomId=${encodeURIComponent(manifest.room.id)}`,
      )
      expect(stillBlockedRes.status()).toBe(200)
      expect(((await stillBlockedRes.json()) as SeatView[]).length).toBe(0)

      // Close peer ticket2 -> free hour restores all seats, while approved M2 hour stays occupied!
      await completeRepairViaUi(techPage, ticket2, '并行工单完工')
      const closed2 = await acceptRepairViaUi(reporterA.page, ticket2, 5, '并行工单验收')
      expect(closed2.status).toBe('CLOSED')

      const restoredSeatsRes = await reporterA.page.request.get(
        `/api/seats?date=${clock.date}&startHour=${freeHour}&endHour=${freeHour + 1}&roomId=${encodeURIComponent(manifest.room.id)}`,
      )
      expect(restoredSeatsRes.status()).toBe(200)
      expect(((await restoredSeatsRes.json()) as SeatView[]).map((s) => s.id).sort()).toEqual(
        [...manifest.room.seatIds].sort(),
      )

      const approvedSlotRes = await reporterA.page.request.get(
        `/api/seats?date=${clock.date}&startHour=${appStartHour}&endHour=${appStartHour + 1}&roomId=${encodeURIComponent(manifest.room.id)}`,
      )
      expect(approvedSlotRes.status()).toBe(200)
      expect(((await approvedSlotRes.json()) as SeatView[]).length).toBe(0)

      // Diagnostics sanity: zero pageErrors and only expected 503 start/accept responses.
      expect(techDiagnostics.pageErrors).toEqual([])
      expect(
        techDiagnostics.unexpectedApiFailures.filter(
          (e) => e !== `POST /api/repairs/${ticket1.id}/start -> 503`,
        ),
      ).toEqual([])
      expect(acceptDiagnostics.pageErrors).toEqual([])
      expect(
        acceptDiagnostics.unexpectedApiFailures.filter(
          (e) => e !== `POST /api/repairs/${ticket1.id}/accept -> 503`,
        ),
      ).toEqual([])
    } finally {
      await clearFaultRules(handle)
      await Promise.all([
        closeRoleSession(reporterA),
        closeRoleSession(dispatcher),
        closeRoleSession(deptReviewer),
        closeRoleSession(venueReviewer),
        techContext.close(),
        acceptContext.close(),
      ])
    }
  })

  test('FC-04, FC-05, FC-06: NEEDS_REVIEW stops polling, enforces review RBAC, blocks premature success, recovers after fix, and handles malformed 200 after commit', async ({
    browser,
  }) => {
    expect(proxy).not.toBeNull()
    const handle = proxy!
    await clearFaultRules(handle)
    await clearFaultEvents(handle)

    const reporterA = await openRoleSession(browser, 'reporterA')
    const dispatcher = await openRoleSession(browser, 'dispatcher')
    const deptReviewer = await openRoleSession(browser, 'deptReviewer')
    const venueReviewer = await openRoleSession(browser, 'venueReviewer')

    const techContext = await browser.newContext()
    const techPage = await techContext.newPage()
    const techDiagnostics: SanitizedDiagnostics = attachSanitizedDiagnostics(
      techPage,
      new Map([['/api/me', new Set([401])]]),
    )

    const techAName = fixtureAccount(manifest, 'technicianA').username
    const techBName = fixtureAccount(manifest, 'technicianB').username

    try {
      await techPage.goto('/')
      await loginViaUi(techPage, 'technicianA')

      // --- Part 1: FC-04 + FC-06 (real HTTP 403 -> NEEDS_REVIEW -> manual review UI) ---
      const ticket = await createRepairViaUi(
        reporterA.page,
        manifest,
        `WP-02c FC-06 人工重新核验验证 ${manifest.runId.slice(0, 8)}`,
        'wp02c-fc06-needs-review-ticket',
      )
      await assignRepairViaUi(dispatcher.page, ticket, techAName)

      await addFaultRule(handle, {
        id: 'fc06-initial-403',
        target: 'seat',
        method: 'PUT',
        pathIncludes: ticket.id,
        pathEndsWith: `/${ticket.id}`,
        mode: 'status_override',
        maxHits: 1,
        statusCode: 403,
        responseBody: {
          code: 'M1_FORBIDDEN',
          message: 'internal token mismatch SECRET_SHOULD_NOT_APPEAR',
        },
      })

      await openRepairDesk(techPage)
      await refreshRepairDesk(techPage)
      const card = ticketCardByReference(techPage, ticket.reference)
      await expect(card).toBeVisible()

      await card.getByRole('button', { name: '开始维修' }).click()
      const start409Promise = techPage.waitForResponse(
        (res) =>
          res.request().method() === 'POST' &&
          new URL(res.url()).pathname === `/api/repairs/${ticket.id}/start`,
      )
      const reloadAfter409 = techPage.waitForResponse(
        (res) =>
          res.request().method() === 'GET' && new URL(res.url()).pathname === '/api/repairs',
      )
      await card.getByRole('button', { name: '确认开工' }).click()
      const start409 = await start409Promise
      await reloadAfter409
      const errBody = (await start409.json().catch(() => null)) as {
        code?: string
        status?: string
        needsReview?: boolean
        retryable?: boolean
        message?: string
      } | null

      expect(start409.status()).toBe(409)
      expect(errBody?.code).toBe('COMMAND_NEEDS_REVIEW')
      expect(errBody?.status).toBe('NEEDS_REVIEW')
      expect(errBody?.needsReview).toBe(true)
      expect(errBody?.retryable).toBe(false)
      expect(errBody?.message ?? '').not.toContain('SECRET_SHOULD_NOT_APPEAR')

      // Verify UI clearly indicates NEEDS_REVIEW and manual recheck entry.
      await expect(card).toContainText('需要重新核验')
      await expect(card).toContainText('自动重试已暂停')
      await expect(card.getByRole('button', { name: '重新核验操作' })).toBeVisible()
      await expect(card).not.toContainText('SECRET_SHOULD_NOT_APPEAR')

      const techNeedsReviewText = (await card.innerText()).replace(/\s+/g, ' ').trim()
      console.log(`[WP02c-UI-OBS-TECH-NEEDS-REVIEW] ${techNeedsReviewText}`)
      expect(techNeedsReviewText).not.toContain('下次核验时间')
      if (process.env.CAMPUS_UI_EVIDENCE_DIR) {
        await card.screenshot({
          path: `${process.env.CAMPUS_UI_EVIDENCE_DIR}/card-tech-needs-review.png`,
        })
      }

      // Also inspect what unauthorized reporterA sees on RepairDesk during START NEEDS_REVIEW.
      await openRepairDesk(reporterA.page)
      await refreshRepairDesk(reporterA.page)
      const reporterCard = ticketCardByReference(reporterA.page, ticket.reference)
      await expect(reporterCard).toBeVisible()
      const reporterRecheckBtnCount = await reporterCard
        .getByRole('button', { name: '重新核验操作' })
        .count()
      const reporterNeedsReviewText = (await reporterCard.innerText()).replace(/\s+/g, ' ').trim()
      expect(reporterRecheckBtnCount).toBe(0)
      expect(reporterNeedsReviewText).not.toContain('下次核验时间')
      console.log(
        `[WP02c-UI-OBS-REPORTER-NEEDS-REVIEW] recheckButtons=${reporterRecheckBtnCount} text=${reporterNeedsReviewText}`,
      )

      await openRepairDesk(dispatcher.page)
      await refreshRepairDesk(dispatcher.page)
      const dispatcherCard = ticketCardByReference(dispatcher.page, ticket.reference)
      await expect(dispatcherCard).toBeVisible()
      expect(await dispatcherCard.getByRole('button', { name: '重新核验操作' }).count()).toBe(0)
      if (process.env.CAMPUS_UI_EVIDENCE_DIR) {
        await reporterCard.screenshot({
          path: `${process.env.CAMPUS_UI_EVIDENCE_DIR}/card-reporter-needs-review.png`,
        })
      }

      // Verify automatic polling has STOPPED while in NEEDS_REVIEW (0 GET /api/repairs over 7s).
      let autoPolls = 0
      const pollCounter = (res: { request: () => { method: () => string }; url: () => string }) => {
        if (
          res.request().method() === 'GET' &&
          new URL(res.url()).pathname === '/api/repairs'
        ) {
          autoPolls += 1
        }
      }
      techPage.on('response', pollCounter)
      await techPage.waitForTimeout(7_000)
      techPage.off('response', pollCounter)
      expect(autoPolls).toBe(0)

      // Conflicting reassign stays blocked (409), and wrong roles cannot invoke START review (403).
      const blockedAssign = await apiPostWithCsrf(
        dispatcher.page,
        `/api/repairs/${ticket.id}/assign`,
        { technician: techBName },
      )
      expect(blockedAssign.status).toBe(409)

      const reporterReview = await apiPostWithCsrf(
        reporterA.page,
        `/api/repairs/${ticket.id}/commands/START/review`,
        {},
      )
      expect(reporterReview.status).toBe(403)

      const dispatcherReview = await apiPostWithCsrf(
        dispatcher.page,
        `/api/repairs/${ticket.id}/commands/START/review`,
        {},
      )
      expect(dispatcherReview.status).toBe(403)

      // Fault still active -> technician clicks 重新核验操作 -> MUST NOT declare success!
      await addFaultRule(handle, {
        id: 'fc06-still-403',
        target: 'seat',
        method: 'PUT',
        pathIncludes: ticket.id,
        pathEndsWith: `/${ticket.id}`,
        mode: 'status_override',
        maxHits: 1,
        statusCode: 403,
        responseBody: { code: 'M1_FORBIDDEN', message: 'still broken' },
      })

      const reviewStillFail = techPage.waitForResponse(
        (res) =>
          res.request().method() === 'POST' &&
          new URL(res.url()).pathname === `/api/repairs/${ticket.id}/commands/START/review`,
      )
      const reloadAfterFailReview = techPage.waitForResponse(
        (res) =>
          res.request().method() === 'GET' && new URL(res.url()).pathname === '/api/repairs',
      )
      await card.getByRole('button', { name: '重新核验操作' }).click()
      const failReviewRes = await reviewStillFail
      await reloadAfterFailReview
      expect(failReviewRes.status()).toBe(200)
      const failReviewBody = (await failReviewRes.json()) as { status: string; needsReview: boolean }
      expect(failReviewBody.status).toBe('NEEDS_REVIEW')
      expect(failReviewBody.needsReview).toBe(true)

      await expect(card).toContainText('需要重新核验')
      await expect(card).not.toContainText('维修中')
      const dbStillBroken = inspectRepairCommandDb(manifest, ticket.id)
      expect(dbStillBroken.orderStatus).toBe('ASSIGNED')
      expect(dbStillBroken.repairBlockCount).toBe(0)
      expect(dbStillBroken.commandReviewedAuditCount).toBe(1)

      // Fault cleared -> technician clicks 重新核验操作 -> safe recovery to IN_PROGRESS!
      await clearFaultRules(handle)
      const reviewRecover = techPage.waitForResponse(
        (res) =>
          res.request().method() === 'POST' &&
          new URL(res.url()).pathname === `/api/repairs/${ticket.id}/commands/START/review`,
      )
      const reloadAfterRecover = techPage.waitForResponse(
        (res) =>
          res.request().method() === 'GET' && new URL(res.url()).pathname === '/api/repairs',
      )
      await card.getByRole('button', { name: '重新核验操作' }).click()
      const recoverRes = await reviewRecover
      await reloadAfterRecover
      expect(recoverRes.status()).toBe(200)
      const recoverBody = (await recoverRes.json()) as { status: string }
      expect(recoverBody.status).toBe('SUCCEEDED')

      await expect(card).toContainText('维修中')
      await expect(card.getByRole('button', { name: '登记完工' })).toBeVisible()

      const dbRecovered = inspectRepairCommandDb(manifest, ticket.id)
      console.log(`[WP02c-FC06-RECOVERED] ${JSON.stringify(dbRecovered)}`)
      expect(dbRecovered.orderStatus).toBe('IN_PROGRESS')
      expect(dbRecovered.repairBlockCount).toBe(1)
      expect(dbRecovered.commandReviewedAuditCount).toBe(2)
      expect(dbRecovered.stepActions).toEqual([
        'REPORTED',
        'ASSIGNED',
        'COMMAND_REVIEWED',
        'COMMAND_REVIEWED',
        'STARTED',
      ])

      await completeRepairViaUi(techPage, ticket, 'FC-06 核验恢复后完工')
      const closed = await acceptRepairViaUi(reporterA.page, ticket, 5, 'FC-06 验收关闭')
      expect(closed.status).toBe('CLOSED')

      // --- Part 2: FC-05 real malformed 200 body AFTER real M1 commit ---
      const malformedTicket = await createRepairViaUi(
        reporterA.page,
        manifest,
        `WP-02c FC-05 畸形200响应验证 ${manifest.runId.slice(0, 8)}`,
        'wp02c-fc05-malformed-ticket',
      )
      await assignRepairViaUi(dispatcher.page, malformedTicket, techAName)

      await addFaultRule(handle, {
        id: 'fc05-malformed-200',
        target: 'seat',
        method: 'PUT',
        pathIncludes: malformedTicket.id,
        pathEndsWith: `/${malformedTicket.id}`,
        mode: 'malformed_after_commit',
        maxHits: 1,
      })

      await openRepairDesk(techPage)
      await refreshRepairDesk(techPage)
      const malformedCard = ticketCardByReference(techPage, malformedTicket.reference)
      await expect(malformedCard).toBeVisible()

      await malformedCard.getByRole('button', { name: '开始维修' }).click()
      const malformedStartPromise = techPage.waitForResponse(
        (res) =>
          res.request().method() === 'POST' &&
          new URL(res.url()).pathname === `/api/repairs/${malformedTicket.id}/start`,
      )
      await malformedCard.getByRole('button', { name: '确认开工' }).click()
      const malformedStart = await malformedStartPromise
      expect(malformedStart.status()).toBe(503)

      const malformedEvents = await getFaultEvents(handle)
      const malformedEvt = malformedEvents.find((e) => e.ruleId === 'fc05-malformed-200')
      expect(malformedEvt?.upstreamStatus).toBe(200)
      expect(malformedEvt?.action).toBe('malformed_after_commit')

      await expect(malformedCard).toContainText('维修中', { timeout: 30_000 })
      const dbMalformedRecovered = inspectRepairCommandDb(manifest, malformedTicket.id)
      console.log(`[WP02c-FC05-MALFORMED-RECOVERED] ${JSON.stringify(dbMalformedRecovered)}`)
      expect(dbMalformedRecovered.orderStatus).toBe('IN_PROGRESS')
      expect(dbMalformedRecovered.repairBlockCount).toBe(1)
      expect(dbMalformedRecovered.stepActions).toEqual(['REPORTED', 'ASSIGNED', 'STARTED'])
      const malformedCmd = dbMalformedRecovered.commands.find((c) => c.operation === 'START')
      expect(malformedCmd?.status).toBe('SUCCEEDED')
      expect(malformedCmd?.everUncertain).toBe(true)

      await completeRepairViaUi(techPage, malformedTicket, 'FC-05 畸形响应恢复后完工')
      const closedMalformed = await acceptRepairViaUi(
        reporterA.page,
        malformedTicket,
        5,
        'FC-05 验收关闭',
      )
      expect(closedMalformed.status).toBe('CLOSED')

      // --- Part 3: CLOSED ticket with independent NOTIFY NEEDS_REVIEW ---
      const notifyClockRes = await reporterA.page.request.get('/api/rooms/time')
      expect(notifyClockRes.status()).toBe(200)
      const notifyClock = (await notifyClockRes.json()) as RoomClockView
      const notifyApplicationHour = notifyClock.hour + 6
      const notifyAppRes = await apiPostWithCsrf<RoomApplicationView>(
        reporterA.page,
        '/api/room-applications',
        {
          roomId: manifest.room.id,
          date: notifyClock.date,
          startHour: notifyApplicationHour,
          endHour: notifyApplicationHour + 1,
          purpose: `WP-02c 独立通知核验 ${manifest.runId.slice(0, 8)}`,
        },
      )
      expect(notifyAppRes.status).toBe(201)
      const notifyApplication = notifyAppRes.body!
      const notifyDept = await apiPostWithCsrf<RoomApplicationView>(
        deptReviewer.page,
        `/api/room-applications/${notifyApplication.id}/decisions`,
        { decision: 'APPROVE', reason: '院系审批通过' },
      )
      expect(notifyDept.status).toBe(200)
      const notifyVenue = await apiPostWithCsrf<RoomApplicationView>(
        venueReviewer.page,
        `/api/room-applications/${notifyApplication.id}/decisions`,
        { decision: 'APPROVE', reason: '场地终审通过' },
      )
      expect(notifyVenue.status).toBe(200)

      const notifyTicket = await createRepairViaUi(
        reporterA.page,
        manifest,
        `WP-02c 独立 NOTIFY 核验 ${manifest.runId.slice(0, 8)}`,
        'wp02c-notify-needs-review-ticket',
      )
      await assignRepairViaUi(dispatcher.page, notifyTicket, techAName)
      await addFaultRule(handle, {
        id: 'fc03-notify-needs-review',
        target: 'approval',
        method: 'PUT',
        pathIncludes: `/internal/approval/repair-notices/${notifyTicket.id}`,
        mode: 'status_override',
        maxHits: 5,
        statusCode: 409,
        responseBody: {
          code: 'M2_APPLICATION_MISSING',
          message: '通知关联的教室申请不存在',
        },
      })
      const startedNotify = await startRepairViaUi(techPage, notifyTicket)
      expect(startedNotify.status).toBe('IN_PROGRESS')
      await expect
        .poll(
          () => inspectRepairCommandDb(manifest, notifyTicket.id)
            .commands.find((command) => command.operation === 'NOTIFY')?.status ?? null,
          { timeout: 30_000, intervals: [500] },
        )
        .toBe('NEEDS_REVIEW')

      const notifyCard = ticketCardByReference(techPage, notifyTicket.reference)
      await expect(notifyCard).toContainText('维修中')
      await expect(notifyCard.getByRole('button', { name: '登记完工' })).toBeVisible()
      const notifyComplete = await completeRepairViaUi(techPage, notifyTicket, '通知待核验时仍可完工')
      expect(notifyComplete.status).toBe('AWAITING_ACCEPTANCE')
      const notifyClosed = await acceptRepairViaUi(
        reporterA.page,
        notifyTicket,
        5,
        '通知待核验时仍可验收',
      )
      expect(notifyClosed.status).toBe('CLOSED')

      await openRepairDesk(dispatcher.page)
      await refreshRepairDesk(dispatcher.page)
      const dispatcherNotifyCard = ticketCardByReference(dispatcher.page, notifyTicket.reference)
      await expect(dispatcherNotifyCard).toContainText('已关闭')
      await expect(dispatcherNotifyCard).toContainText('通知自动重试已暂停')
      const notifyReviewButton = dispatcherNotifyCard.getByRole('button', { name: '重新核验通知' })
      await expect(notifyReviewButton).toBeVisible()

      await clearFaultRules(handle)
      const notifyReviewPromise = dispatcher.page.waitForResponse(
        (res) =>
          res.request().method() === 'POST' &&
          new URL(res.url()).pathname === `/api/repairs/${notifyTicket.id}/commands/NOTIFY/review`,
      )
      const notifyReloadPromise = dispatcher.page.waitForResponse(
        (res) =>
          res.request().method() === 'GET' &&
          new URL(res.url()).pathname === '/api/repairs',
      )
      await notifyReviewButton.click()
      expect((await notifyReviewPromise).status()).toBe(200)
      await notifyReloadPromise
      await expect
        .poll(
          () => inspectRepairCommandDb(manifest, notifyTicket.id)
            .commands.find((command) => command.operation === 'NOTIFY')?.status ?? null,
          { timeout: 30_000, intervals: [500] },
        )
        .toBe('SUCCEEDED')
      await expect(dispatcherNotifyCard).not.toContainText('通知自动重试已暂停')

      expect(techDiagnostics.pageErrors).toEqual([])
      expect(
        techDiagnostics.unexpectedApiFailures.filter(
          (e) =>
            e !== `POST /api/repairs/${ticket.id}/start -> 409` &&
            e !== `POST /api/repairs/${malformedTicket.id}/start -> 503`,
        ),
      ).toEqual([])
    } finally {
      await clearFaultRules(handle)
      await Promise.all([
        closeRoleSession(reporterA),
        closeRoleSession(dispatcher),
        closeRoleSession(deptReviewer),
        closeRoleSession(venueReviewer),
        techContext.close(),
      ])
    }
  })
})
