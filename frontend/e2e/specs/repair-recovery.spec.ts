import { expect, test } from '@playwright/test'
import { attachSanitizedDiagnostics, loginViaUi, type SanitizedDiagnostics } from '../auth'
import { recordBusinessObservation } from '../business'
import {
  inspectRepairFaultDb,
  probeLoopbackHealth,
  startOwnedSeatService,
  stopOwnedSeatService,
} from '../fault'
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

test.use({ trace: 'off' })

test.describe('M3 Cross-Service Fault Injection & Auto-Recovery E2E (WP-02b)', () => {
  test.setTimeout(210_000)

  test('FT-01 to FT-05: M1 outage during repair start enters pending, guards duplicates, auto-recovers without manual refresh, and stays consistent', async ({
    browser,
  }) => {
    const manifest: CampusFixtureManifest = loadReadyManifest()
    const reporterA = await openRoleSession(browser, 'reporterA')
    const dispatcher = await openRoleSession(browser, 'dispatcher')

    // Dedicated technicianA context so we can inspect sanitized diagnostics including expected 503 start responses.
    const techContext = await browser.newContext()
    const techPage = await techContext.newPage()
    const techDiagnostics: SanitizedDiagnostics = attachSanitizedDiagnostics(
      techPage,
      new Map([['/api/me', new Set([401])]]),
    )

    const techAName = fixtureAccount(manifest, 'technicianA').username
    const techBName = fixtureAccount(manifest, 'technicianB').username
    let seatStopped = false

    try {
      await techPage.goto('/')
      await loginViaUi(techPage, 'technicianA')

      // Arrange: create a live M1 seat reservation in the fixture room so FT-05 verifies post-recovery cancellation without violation.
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
        label: 'wp02b-affected-reservation',
      })

      // Arrange: create repair via UI (reporterA) and assign via UI (dispatcher) -> ASSIGNED.
      const ticket = await createRepairViaUi(
        reporterA.page,
        manifest,
        `WP-02b M1 断线恢复验证 ${manifest.runId.slice(0, 8)}`,
        'wp02b-fault-recovery-ticket',
      )
      expect(ticket.status).toBe('REPORTED')
      expect(ticket.reference).toMatch(/^BX-/)

      const assigned = await assignRepairViaUi(dispatcher.page, ticket, techAName)
      expect(assigned.status).toBe('ASSIGNED')
      expect(assigned.technician).toBe(techAName)

      // Technician opens RepairDesk while all services are UP and keeps the page open.
      await openRepairDesk(techPage)
      await refreshRepairDesk(techPage)
      const card = ticketCardByReference(techPage, ticket.reference)
      await expect(card).toBeVisible()
      await expect(card.getByRole('button', { name: '开始维修' })).toBeVisible()

      // FT-01: safely stop ONLY this run's owned M1 seat service.
      const t0 = Date.now()
      const stopResult = stopOwnedSeatService(manifest)
      seatStopped = true
      const tSeatStopped = Date.now()
      expect(stopResult.service).toBe('seat')
      expect(stopResult.port).toBe(8092)
      expect(stopResult.remainingProcessCount).toBeGreaterThanOrEqual(4)

      // Record live readiness & liveness across services while M1 is down.
      const healthSnapshot = {
        seatReadiness: await probeLoopbackHealth('http://127.0.0.1:8092/actuator/health/readiness'),
        seatLiveness: await probeLoopbackHealth('http://127.0.0.1:8092/actuator/health/liveness'),
        repairReadiness: await probeLoopbackHealth('http://127.0.0.1:8094/actuator/health/readiness'),
        repairLiveness: await probeLoopbackHealth('http://127.0.0.1:8094/actuator/health/liveness'),
        approvalReadiness: await probeLoopbackHealth('http://127.0.0.1:8093/actuator/health/readiness'),
        approvalLiveness: await probeLoopbackHealth('http://127.0.0.1:8093/actuator/health/liveness'),
        platformReadiness: await probeLoopbackHealth('http://127.0.0.1:8091/actuator/health/readiness'),
        platformLiveness: await probeLoopbackHealth('http://127.0.0.1:8091/actuator/health/liveness'),
        gatewayHealth: await probeLoopbackHealth('http://127.0.0.1:18171/health'),
      }
      console.log(`[WP02b-HEALTH-OFFLINE] ${JSON.stringify(healthSnapshot)}`)

      expect(healthSnapshot.seatReadiness.ok).toBe(false)
      expect(healthSnapshot.seatLiveness.ok).toBe(false)
      expect(healthSnapshot.repairLiveness.ok).toBe(true)
      expect(healthSnapshot.repairReadiness.ok).toBe(true)
      expect(healthSnapshot.platformLiveness.ok).toBe(true)

      // Verify auth (/api/me) and M3 list (/api/repairs) still respond while M1 is offline.
      const meWhileDown = await techPage.request.get('/api/me')
      expect(meWhileDown.status()).toBe(200)
      const repairsWhileDown = await techPage.request.get('/api/repairs')
      expect(repairsWhileDown.status()).toBe(200)

      // Track automatic GET /api/repairs polls on technicianA's page.
      const pollTimestampsMs: number[] = []
      const pollStatuses: number[] = []
      const onRepairListResponse = (response: {
        request: () => { method: () => string }
        url: () => string
        status: () => number
      }) => {
        if (
          response.request().method() === 'GET' &&
          new URL(response.url()).pathname === '/api/repairs'
        ) {
          pollTimestampsMs.push(Date.now() - t0)
          pollStatuses.push(response.status())
        }
      }
      techPage.on('response', onRepairListResponse)

      // Technician triggers real UI Start while M1 is offline.
      await card.getByRole('button', { name: '开始维修' }).click()
      const startPostPromise = techPage.waitForResponse(
        (response) =>
          response.request().method() === 'POST' &&
          new URL(response.url()).pathname === `/api/repairs/${ticket.id}/start`,
      )
      const postReloadPromise = techPage.waitForResponse(
        (response) =>
          response.request().method() === 'GET' &&
          new URL(response.url()).pathname === '/api/repairs',
      )
      const tStartClick = Date.now()
      await card.getByRole('button', { name: '确认开工' }).click()

      const startResponse = await startPostPromise
      const startDurationMs = Date.now() - tStartClick
      const startStatus = startResponse.status()
      const startBody = (await startResponse.json().catch(() => null)) as {
        message?: string
        code?: string
        status?: string
        needsReview?: boolean
      } | null
      await postReloadPromise

      // Verify real M3 offline start contract (503 + pending command enqueued, no premature success/block).
      expect(startStatus).toBe(503)
      expect(startBody?.code).toBe('COMMAND_OUTCOME_PENDING')
      expect(startBody?.status).toBe('UNCERTAIN')
      expect(startBody?.needsReview).toBe(false)
      expect(startBody?.message ?? '').toContain('操作正在安全同步')

      await expect(card).toContainText('结果未确认')
      await expect(card).toContainText('系统正在安全核验')
      await expect(card).not.toContainText('维修中')
      await expect(techPage.getByRole('alert')).toContainText('结果尚未确认')

      const listAfterStartRes = await techPage.request.get('/api/repairs')
      expect(listAfterStartRes.status()).toBe(200)
      const ticketPending = ((await listAfterStartRes.json()) as RepairTicketView[]).find(
        (item) => item.id === ticket.id,
      )
      expect(ticketPending?.status).toBe('ASSIGNED')
      expect(ticketPending?.pendingAction).toBe('START')
      expect(ticketPending?.canStart).toBe(false)
      expect(ticketPending?.canComplete).toBe(false)
      expect(ticketPending?.canAssign).toBe(false)
      expect(ticketPending?.canAccept).toBe(false)

      const dbOffline = inspectRepairFaultDb(manifest, ticket.id)
      expect(dbOffline.orderStatus).toBe('ASSIGNED')
      expect(dbOffline.reference).toBe(ticket.reference)
      expect(dbOffline.commandCount).toBe(1)
      expect(dbOffline.pendingCommandCount).toBe(1)
      expect(dbOffline.startCommandExists).toBe(true)
      expect(dbOffline.startCommandCompleted).toBe(false)
      expect(dbOffline.repairBlockCount).toBe(0)
      expect(dbOffline.stepActions).toEqual(['REPORTED', 'ASSIGNED'])

      // FT-02: observe automatic polling while M1 stays offline (no manual refresh, bounded backoff, no storm).
      const pollsBeforeWindow = pollTimestampsMs.length
      await expect
        .poll(() => pollTimestampsMs.length - pollsBeforeWindow, {
          timeout: 14_000,
          intervals: [500],
        })
        .toBeGreaterThanOrEqual(2)
      const pollsDuringOutage = pollTimestampsMs.length - pollsBeforeWindow
      expect(pollsDuringOutage).toBeLessThanOrEqual(5)
      await expect(card).toContainText('结果未确认')
      await expect(card).toContainText(ticket.reference)

      // FT-03: verify duplicate submit & conflicting action protection while pending.
      await expect(card.getByRole('button', { name: '开始维修' })).toHaveCount(0)
      await expect(card.getByRole('button', { name: '确认开工' })).toHaveCount(0)

      const duplicateStart = await apiPostWithCsrf(techPage, `/api/repairs/${ticket.id}/start`, {})
      expect(duplicateStart.status).toBe(503)

      const conflictingAssign = await apiPostWithCsrf(
        dispatcher.page,
        `/api/repairs/${ticket.id}/assign`,
        { technician: techBName },
      )
      expect(conflictingAssign.status).toBe(409)

      const dbAfterDuplicates = inspectRepairFaultDb(manifest, ticket.id)
      expect(dbAfterDuplicates.commandCount).toBe(1)
      expect(dbAfterDuplicates.pendingCommandCount).toBe(1)
      expect(dbAfterDuplicates.repairBlockCount).toBe(0)
      expect(dbAfterDuplicates.stepActions).toEqual(['REPORTED', 'ASSIGNED'])

      // FT-04: restart ONLY this run's owned M1 seat service and wait for automatic UI convergence (NO manual refresh!).
      const tRestartBegin = Date.now()
      const startSeatResult = startOwnedSeatService(manifest)
      seatStopped = false
      const tSeatReady = Date.now()
      expect(startSeatResult.service).toBe('seat')
      expect(startSeatResult.ready).toBe(true)
      expect(startSeatResult.startedPid).not.toBe(stopResult.stoppedPid)

      // Page stays untouched — wait for RepairDeliveryJob retry (<=17s) + RepairDesk auto-poll (<=30s).
      await expect(card).toContainText('维修中', { timeout: 65_000 })
      await expect(card).not.toContainText('结果未确认', { timeout: 5_000 })
      await expect(card.getByRole('button', { name: '登记完工' })).toBeVisible({ timeout: 5_000 })
      const tUiConverged = Date.now()

      techPage.off('response', onRepairListResponse)

      // FT-05: verify full cross-service consistency, M1 block, reservation cancellation, and normal completion/release.
      const listRecoveredRes = await techPage.request.get('/api/repairs')
      expect(listRecoveredRes.status()).toBe(200)
      const recovered = ((await listRecoveredRes.json()) as RepairTicketView[]).find(
        (item) => item.id === ticket.id,
      )
      expect(recovered?.id).toBe(ticket.id)
      expect(recovered?.reference).toBe(ticket.reference)
      expect(recovered?.status).toBe('IN_PROGRESS')
      expect(recovered?.pendingAction).toBeNull()
      expect(recovered?.canComplete).toBe(true)
      expect(recovered?.steps.map((s) => s.action)).toEqual(['REPORTED', 'ASSIGNED', 'STARTED'])

      const dbRecovered = inspectRepairFaultDb(manifest, ticket.id)
      expect(dbRecovered.orderStatus).toBe('IN_PROGRESS')
      expect(dbRecovered.commandCount).toBe(1)
      expect(dbRecovered.pendingCommandCount).toBe(0)
      expect(dbRecovered.startCommandExists).toBe(true)
      expect(dbRecovered.startCommandCompleted).toBe(true)
      expect(dbRecovered.repairBlockCount).toBe(1)
      expect(dbRecovered.repairBlockReleased).toBe(false)
      expect(dbRecovered.cancelledReservationCount).toBe(1)
      expect(dbRecovered.stepActions).toEqual(['REPORTED', 'ASSIGNED', 'STARTED'])

      // Verify M1 room is blocked and affected reservation is CANCELLED_REPAIR without violation.
      const blockedSeatsRes = await reporterA.page.request.get(
        `/api/seats?date=${clock.date}&startHour=${bookingStart + 1}&endHour=${bookingStart + 2}&roomId=${encodeURIComponent(manifest.room.id)}`,
      )
      expect(blockedSeatsRes.status()).toBe(200)
      expect(((await blockedSeatsRes.json()) as SeatView[]).length).toBe(0)

      const reservationsRes = await reporterA.page.request.get('/api/reservations')
      expect(reservationsRes.status()).toBe(200)
      const affectedBooking = ((await reservationsRes.json()) as ReservationView[]).find(
        (item) => item.id === reservation.id,
      )
      expect(affectedBooking?.status).toBe('CANCELLED_REPAIR')
      expect(affectedBooking?.repairReference).toBe(ticket.reference)

      // Complete and accept ticket via real UI -> verify M1 block released & seats restored.
      await completeRepairViaUi(techPage, ticket, 'WP-02b 故障恢复后完成检修')
      const closed = await acceptRepairViaUi(reporterA.page, ticket, 5, 'WP-02b 自动恢复验收通过')
      expect(closed.status).toBe('CLOSED')
      expect(closed.pendingAction).toBeNull()

      const restoredSeatsRes = await reporterA.page.request.get(
        `/api/seats?date=${clock.date}&startHour=${bookingStart + 1}&endHour=${bookingStart + 2}&roomId=${encodeURIComponent(manifest.room.id)}`,
      )
      expect(restoredSeatsRes.status()).toBe(200)
      const restoredSeats = (await restoredSeatsRes.json()) as SeatView[]
      expect(restoredSeats.map((s) => s.id).sort()).toEqual([...manifest.room.seatIds].sort())

      const dbFinal = inspectRepairFaultDb(manifest, ticket.id)
      expect(dbFinal.orderStatus).toBe('CLOSED')
      expect(dbFinal.pendingCommandCount).toBe(0)
      expect(dbFinal.repairBlockCount).toBe(1)
      expect(dbFinal.repairBlockReleased).toBe(true)
      expect(dbFinal.stepActions).toEqual([
        'REPORTED',
        'ASSIGNED',
        'STARTED',
        'COMPLETED',
        'ACCEPTED',
      ])

      // Verify sanitized diagnostics: zero pageErrors, and only expected 503 start failures in console/api.
      expect(techDiagnostics.pageErrors).toEqual([])
      const unexpectedApi = techDiagnostics.unexpectedApiFailures.filter(
        (entry) => entry !== `POST /api/repairs/${ticket.id}/start -> 503`,
      )
      const unexpectedConsole = techDiagnostics.consoleErrors.filter(
        (entry) => !/status of 503\b/.test(entry),
      )
      expect(unexpectedApi).toEqual([])
      expect(unexpectedConsole).toEqual([])

      const timeline = {
        runId: manifest.runId,
        ticketId: ticket.id,
        reference: ticket.reference,
        stoppedSeatPid: stopResult.stoppedPid,
        restartedSeatPid: startSeatResult.startedPid,
        seatStopMs: tSeatStopped - t0,
        startPostStatus: startStatus,
        startPostDurationMs: startDurationMs,
        pollsDuringOutage,
        totalPollsObserved: pollTimestampsMs.length,
        pollOffsetsMs: pollTimestampsMs,
        pollStatuses,
        seatRestartDurationMs: tSeatReady - tRestartBegin,
        autoRecoverAfterSeatReadyMs: tUiConverged - tSeatReady,
        totalOutageToUiConvergedMs: tUiConverged - tStartClick,
      }
      console.log(`[WP02b-TIMELINE] ${JSON.stringify(timeline)}`)
    } finally {
      if (seatStopped) {
        try {
          startOwnedSeatService(manifest)
        } catch {
          // Leave remaining services in state.json for cleanup.ps1 if restart fails.
        }
      }
      await Promise.all([
        closeRoleSession(reporterA),
        closeRoleSession(dispatcher),
        techContext.close(),
      ])
    }
  })
})
