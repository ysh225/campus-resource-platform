import { expect, test } from '@playwright/test'
import { recordBusinessObservation } from '../business'
import { fixtureAccount } from '../fixture'
import {
  acceptRepairViaUi,
  apiPostWithCsrf,
  assignRepairViaUi,
  closeRoleSession,
  completeRepairViaUi,
  createRepairViaUi,
  loadReadyManifest,
  openRoleSession,
  startRepairViaUi,
  ticketCardByReference,
} from '../repair-helpers'

// Keep trace disabled for authenticated browser flows so no password, Cookie, or CSRF token is written to trace.zip.
test.use({ trace: 'off' })
test.describe.configure({ timeout: 120_000 })

interface CampusTimeView {
  date: string
  hour: number
  fixed: boolean
  canBookCurrentHour: boolean
}

interface SeatView {
  id: string
  roomId: string
  label: string
}

interface ReservationView {
  id: string
  reference: string
  seatId: string
  roomId: string
  status: 'RESERVED' | 'CHECKED_IN' | 'MISSED' | 'CANCELLED_REPAIR'
  repairReference: string | null
}

interface RoomApplicationView {
  id: string
  reference: string
  roomId: string
  status: 'DEPT_PENDING' | 'VENUE_PENDING' | 'APPROVED' | 'REJECTED' | 'EXPIRED'
}

test.describe('M3 Multi-Ticket & M1/M2 Cross-Module E2E (WP-02a-3)', () => {
  test('M3-E2E-06 handles two independent tickets in the same fixture room with independent M1 repair blocks', async ({
    browser,
  }) => {
    const manifest = loadReadyManifest()
    const techAName = fixtureAccount(manifest, 'technicianA').username
    const techBName = fixtureAccount(manifest, 'technicianB').username
    const reporter = await openRoleSession(browser, 'reporterA')
    const dispatcher = await openRoleSession(browser, 'dispatcher')
    const techA = await openRoleSession(browser, 'technicianA')
    const techB = await openRoleSession(browser, 'technicianB')

    try {
      const timeResponse = await reporter.page.request.get('/api/rooms/time')
      expect(timeResponse.status()).toBe(200)
      const clock = (await timeResponse.json()) as CampusTimeView
      const slotStart = clock.canBookCurrentHour ? clock.hour : clock.hour + 1
      const slotQuery = `/api/seats?date=${clock.date}&startHour=${slotStart}&endHour=${slotStart + 1}&roomId=${encodeURIComponent(manifest.room.id)}`

      // Baseline: both fixture seats are available before any repair block
      const beforeSeatsRes = await reporter.page.request.get(slotQuery)
      expect(beforeSeatsRes.status()).toBe(200)
      const beforeSeats = (await beforeSeatsRes.json()) as SeatView[]
      expect(beforeSeats.map((seat) => seat.id).sort()).toEqual([...manifest.room.seatIds].sort())

      // Create two distinct tickets on the same fixture room
      const ticket1 = await createRepairViaUi(
        reporter.page,
        manifest,
        `E2E-06 同室工单一：插座松动 ${manifest.runId.slice(0, 8)}`,
        'm3-e2e-06-ticket-1',
      )
      const ticket2 = await createRepairViaUi(
        reporter.page,
        manifest,
        `E2E-06 同室工单二：门锁卡滞 ${manifest.runId.slice(0, 8)}`,
        'm3-e2e-06-ticket-2',
      )
      expect(ticket1.id).not.toBe(ticket2.id)
      expect(ticket1.reference).not.toBe(ticket2.reference)
      await expect(ticketCardByReference(reporter.page, ticket1.reference)).toBeVisible()
      await expect(ticketCardByReference(reporter.page, ticket2.reference)).toBeVisible()

      // Dispatch & start BOTH tickets so two independent seat_repair_block rows exist
      await assignRepairViaUi(dispatcher.page, ticket1, techAName)
      await assignRepairViaUi(dispatcher.page, ticket2, techBName)
      const started1 = await startRepairViaUi(techA.page, ticket1)
      const started2 = await startRepairViaUi(techB.page, ticket2)
      expect(started1.status).toBe('IN_PROGRESS')
      expect(started2.status).toBe('IN_PROGRESS')

      // While both blocks are active, M1 room search returns empty and booking is rejected (409)
      const bothBlockedRes = await reporter.page.request.get(slotQuery)
      expect(bothBlockedRes.status()).toBe(200)
      expect(((await bothBlockedRes.json()) as SeatView[]).length).toBe(0)

      // Close ticket1 while ticket2 remains IN_PROGRESS
      await completeRepairViaUi(techA.page, ticket1, '插座已加固完成')
      const closed1 = await acceptRepairViaUi(reporter.page, ticket1, 5, '工单一验收通过')
      expect(closed1.status).toBe('CLOSED')

      // Intermediate state verification: ticket2's repair block STILL keeps room restricted!
      const stillBlockedRes = await reporter.page.request.get(slotQuery)
      expect(stillBlockedRes.status()).toBe(200)
      expect(((await stillBlockedRes.json()) as SeatView[]).length).toBe(0)
      const blockedBooking = await apiPostWithCsrf(reporter.page, '/api/reservations', {
        seatId: manifest.room.seatIds[0],
        date: clock.date,
        startHour: slotStart,
        endHour: slotStart + 1,
      })
      expect(blockedBooking.status).toBe(409)

      // Close ticket2 -> room recovers availability
      await completeRepairViaUi(techB.page, ticket2, '门锁已润滑复位')
      const closed2 = await acceptRepairViaUi(reporter.page, ticket2, 5, '工单二验收通过')
      expect(closed2.status).toBe('CLOSED')

      const recoveredRes = await reporter.page.request.get(slotQuery)
      expect(recoveredRes.status()).toBe(200)
      const recoveredSeats = (await recoveredRes.json()) as SeatView[]
      expect(recoveredSeats.map((seat) => seat.id).sort()).toEqual([...manifest.room.seatIds].sort())
    } finally {
      await Promise.all([
        closeRoleSession(reporter),
        closeRoleSession(dispatcher),
        closeRoleSession(techA),
        closeRoleSession(techB),
      ])
    }
  })

  test('M3-E2E-07 integrates M3 repair start/close with live M1 seat reservation and M2 approved room application', async ({
    browser,
  }) => {
    const manifest = loadReadyManifest()
    const techAName = fixtureAccount(manifest, 'technicianA').username
    const reporterA = await openRoleSession(browser, 'reporterA')
    const reporterB = await openRoleSession(browser, 'reporterB')
    const dispatcher = await openRoleSession(browser, 'dispatcher')
    const techA = await openRoleSession(browser, 'technicianA')
    const deptReviewer = await openRoleSession(browser, 'deptReviewer')
    const venueReviewer = await openRoleSession(browser, 'venueReviewer')

    try {
      const timeResponse = await reporterA.page.request.get('/api/rooms/time')
      expect(timeResponse.status()).toBe(200)
      const clock = (await timeResponse.json()) as CampusTimeView
      expect(clock.fixed).toBe(true)

      const bookingStart = clock.canBookCurrentHour ? clock.hour : clock.hour + 1
      const appStart = Math.max(bookingStart + 2, 14)
      const appEnd = appStart + 2

      // 1. Prepare a real M1 seat_reservation by reporterA on fixture seat A01
      const bookingResult = await apiPostWithCsrf<ReservationView>(
        reporterA.page,
        '/api/reservations',
        {
          seatId: manifest.room.seatIds[0],
          date: clock.date,
          startHour: bookingStart,
          endHour: bookingStart + 1,
        },
      )
      expect(bookingResult.status).toBe(201)
      const reservation = bookingResult.body!
      expect(reservation.status).toBe('RESERVED')
      recordBusinessObservation({
        kind: 'reservation',
        id: reservation.id,
        reference: reservation.reference,
        label: 'm3-e2e-07-seat',
      })

      // 2. Prepare a real M2 room_application by reporterB and approve through deptReviewer + venueReviewer
      const appSubmit = await apiPostWithCsrf<RoomApplicationView>(
        reporterB.page,
        '/api/room-applications',
        {
          roomId: manifest.room.id,
          date: clock.date,
          startHour: appStart,
          endHour: appEnd,
          purpose: `E2E-07 跨模块联动审批占用 ${manifest.runId.slice(0, 8)}`,
        },
      )
      expect(appSubmit.status).toBe(201)
      const application = appSubmit.body!
      expect(application.status).toBe('DEPT_PENDING')
      recordBusinessObservation({
        kind: 'roomApplication',
        id: application.id,
        reference: application.reference,
        label: 'm3-e2e-07-app',
      })

      const deptDecision = await apiPostWithCsrf<RoomApplicationView>(
        deptReviewer.page,
        `/api/room-applications/${application.id}/decisions`,
        { decision: 'APPROVE', reason: 'E2E 院系审批通过' },
      )
      expect(deptDecision.status).toBe(200)
      expect(deptDecision.body?.status).toBe('VENUE_PENDING')

      const venueDecision = await apiPostWithCsrf<RoomApplicationView>(
        venueReviewer.page,
        `/api/room-applications/${application.id}/decisions`,
        { decision: 'APPROVE', reason: 'E2E 场地审批通过并生成教室占用' },
      )
      expect(venueDecision.status).toBe(200)
      expect(venueDecision.body?.status).toBe('APPROVED')

      // 3. Drive real M3 UI: create repair, assign, and START repair
      const ticket = await createRepairViaUi(
        reporterA.page,
        manifest,
        `E2E-07 跨模块联动报修 ${manifest.runId.slice(0, 8)}`,
        'm3-e2e-07-repair',
      )
      await assignRepairViaUi(dispatcher.page, ticket, techAName)
      const started = await startRepairViaUi(techA.page, ticket)
      expect(started.status).toBe('IN_PROGRESS')

      // 4. Verify M1 effects: room blocked, reservation cancelled as CANCELLED_REPAIR (not MISSED/violation)
      const recoverySlotStart = bookingStart + 1
      const blockedCheck = await reporterA.page.request.get(
        `/api/seats?date=${clock.date}&startHour=${recoverySlotStart}&endHour=${recoverySlotStart + 1}&roomId=${encodeURIComponent(manifest.room.id)}`,
      )
      expect(blockedCheck.status()).toBe(200)
      expect(((await blockedCheck.json()) as SeatView[]).length).toBe(0)

      const historyRes = await reporterA.page.request.get('/api/reservations')
      expect(historyRes.status()).toBe(200)
      const history = (await historyRes.json()) as ReservationView[]
      const cancelledBooking = history.find((item) => item.id === reservation.id)
      expect(cancelledBooking).toBeDefined()
      expect(cancelledBooking?.status).toBe('CANCELLED_REPAIR')
      expect(cancelledBooking?.repairReference).toBe(ticket.reference)

      // 5. Verify M2 approved application stays APPROVED (per real contract: hold preserved, notice queued)
      const appsRes = await reporterB.page.request.get('/api/room-applications')
      expect(appsRes.status()).toBe(200)
      const apps = (await appsRes.json()) as RoomApplicationView[]
      const approvedApp = apps.find((item) => item.id === application.id)
      expect(approvedApp?.status).toBe('APPROVED')

      // 6. Complete & accept repair via real UI -> M1 repair block released (non-held slot recovers)
      await completeRepairViaUi(techA.page, ticket, '跨模块联动检修完成')
      const closed = await acceptRepairViaUi(reporterA.page, ticket, 5, '联动验收通过')
      expect(closed.status).toBe('CLOSED')

      const afterCloseSeatsRes = await reporterA.page.request.get(
        `/api/seats?date=${clock.date}&startHour=${recoverySlotStart}&endHour=${recoverySlotStart + 1}&roomId=${encodeURIComponent(manifest.room.id)}`,
      )
      expect(afterCloseSeatsRes.status()).toBe(200)
      const afterCloseSeats = (await afterCloseSeatsRes.json()) as SeatView[]
      expect(afterCloseSeats.map((seat) => seat.id).sort()).toEqual([...manifest.room.seatIds].sort())
    } finally {
      await Promise.all([
        closeRoleSession(reporterA),
        closeRoleSession(reporterB),
        closeRoleSession(dispatcher),
        closeRoleSession(techA),
        closeRoleSession(deptReviewer),
        closeRoleSession(venueReviewer),
      ])
    }
  })
})
