import { expect, test } from '@playwright/test'
import { fixtureAccount } from '../fixture'
import { loginViaUi, logoutViaUi } from '../auth'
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
  returnRepairViaUi,
  startRepairViaUi,
  ticketCardByReference,
  type RepairTicketView,
} from '../repair-helpers'

// Keep trace disabled for authenticated browser flows so no password, Cookie, or CSRF token is written to trace.zip.
test.use({ trace: 'off' })
test.describe.configure({ timeout: 90_000 })

test.describe('M3 Core Repair Business E2E (WP-02a-3)', () => {
  test('M3-E2E-01 creates a repair ticket with BX reference, required-field guard, and single submission', async ({
    browser,
  }) => {
    const manifest = loadReadyManifest()
    const reporter = await openRoleSession(browser, 'reporterA')
    try {
      await openRepairDesk(reporter.page)

      const roomsPromise = reporter.page.waitForResponse(
        (response) =>
          response.request().method() === 'GET' &&
          new URL(response.url()).pathname === '/api/repairs/rooms',
      )
      await reporter.page.getByRole('button', { name: '新建报修' }).click()
      const roomsResponse = await roomsPromise
      expect(roomsResponse.status()).toBe(200)
      const rooms: { id: string; building: string | null }[] = await roomsResponse.json()
      const picker = reporter.page.getByLabel(/^报修教室/)
      await expect(picker.locator('option')).toHaveCount(rooms.length)
      await expect(reporter.page.getByRole('navigation', { name: '教室分页' })).toHaveCount(0)

      await reporter.page.getByLabel(/^教学楼/).selectOption(manifest.room.building)
      const filtered = rooms.filter(room => room.building === manifest.room.building)
      await expect(picker.locator('option')).toHaveCount(filtered.length)
      await picker.selectOption(manifest.room.id)

      const submitButton = reporter.page.getByRole('button', { name: '提交报修' })
      await expect(submitButton).toBeDisabled()
      await reporter.page.getByLabel(/^故障描述/).fill('   ')
      await expect(submitButton).toBeDisabled()

      const description = `E2E-01 投影仪信号异常 ${manifest.runId.slice(0, 8)}`
      await reporter.page.getByLabel(/^故障描述/).fill(description)
      await expect(submitButton).toBeEnabled()

      let postCount = 0
      reporter.page.on('request', (request) => {
        if (request.method() === 'POST' && new URL(request.url()).pathname === '/api/repairs') {
          postCount++
        }
      })

      const createPromise = reporter.page.waitForResponse(
        (response) =>
          response.request().method() === 'POST' &&
          new URL(response.url()).pathname === '/api/repairs',
      )
      await submitButton.click()
      const createResponse = await createPromise
      expect(createResponse.status()).toBe(201)
      expect(postCount).toBe(1)

      const ticket = (await createResponse.json()) as RepairTicketView
      const { recordBusinessObservation } = await import('../business')
      recordBusinessObservation({
        kind: 'repair',
        id: ticket.id,
        reference: ticket.reference,
        label: 'm3-e2e-01',
      })

      expect(ticket.id).toMatch(/^[0-9a-f-]{36}$/)
      expect(ticket.reference).toMatch(/^BX-/)
      expect(ticket.status).toBe('REPORTED')
      expect(ticket.roomId).toBe(manifest.room.id)
      expect(ticket.reporter).toBe(fixtureAccount(manifest, 'reporterA').username)
      expect(ticket.technician).toBeNull()

      await expect(reporter.page.getByText('报修已提交')).toBeVisible()
      await expect(reporter.page.getByRole('button', { name: '新建报修' })).toBeVisible()

      const card = ticketCardByReference(reporter.page, ticket.reference)
      await expect(card).toBeVisible()
      await expect(card).toContainText('待派单')
      await expect(card).toContainText(ticket.reference)
      await expect(card).toContainText(manifest.room.name)
      await expect(card).toContainText(description)
    } finally {
      await closeRoleSession(reporter)
    }
  })

  test('M3-E2E-02 & M3-E2E-08 complete full repair lifecycle and verify persistence across reload and re-login', async ({
    browser,
  }) => {
    const manifest = loadReadyManifest()
    const techAName = fixtureAccount(manifest, 'technicianA').username
    const reporter = await openRoleSession(browser, 'reporterA')
    const dispatcher = await openRoleSession(browser, 'dispatcher')
    const techA = await openRoleSession(browser, 'technicianA')
    try {
      const description = `E2E-02 空调异响闭环验证 ${manifest.runId.slice(0, 8)}`
      const created = await createRepairViaUi(reporter.page, manifest, description, 'm3-e2e-02')
      expect(created.status).toBe('REPORTED')
      expect(created.reference).toMatch(/^BX-/)

      // REPORTED -> ASSIGNED
      const assigned = await assignRepairViaUi(dispatcher.page, created, techAName)
      expect(assigned.status).toBe('ASSIGNED')
      expect(assigned.technician).toBe(techAName)
      expect(assigned.canAssign).toBe(true)

      // ASSIGNED -> IN_PROGRESS
      const started = await startRepairViaUi(techA.page, created)
      expect(started.status).toBe('IN_PROGRESS')
      expect(started.pendingAction ?? null).toBeNull()
      expect(started.canComplete).toBe(true)
      expect(started.canStart).toBe(false)

      // Reload persistence check while IN_PROGRESS
      await techA.page.reload()
      await openRepairDesk(techA.page)
      const inProgressCard = ticketCardByReference(techA.page, created.reference)
      await expect(inProgressCard).toContainText('维修中')
      await expect(inProgressCard).toContainText(techAName)
      await expect(inProgressCard.getByRole('button', { name: '登记完工' })).toBeVisible()

      // IN_PROGRESS -> AWAITING_ACCEPTANCE
      const completionNote = '已更换风机轴承并完成运行测试'
      const completed = await completeRepairViaUi(techA.page, created, completionNote)
      expect(completed.status).toBe('AWAITING_ACCEPTANCE')
      expect(completed.canComplete).toBe(false)

      // AWAITING_ACCEPTANCE -> CLOSED
      const evaluation = '响应迅速，异响已消除'
      const accepted = await acceptRepairViaUi(reporter.page, created, 5, evaluation)
      expect(accepted.status).toBe('CLOSED')
      expect(accepted.rating).toBe(5)
      expect(accepted.evaluation).toBe(evaluation)
      expect(accepted.canAssign).toBe(false)
      expect(accepted.canStart).toBe(false)
      expect(accepted.canComplete).toBe(false)
      expect(accepted.canAccept).toBe(false)

      const closedCard = ticketCardByReference(reporter.page, created.reference)
      await expect(closedCard).toContainText('已关闭')
      await expect(closedCard).toContainText('5 / 5')
      await expect(closedCard).toContainText(evaluation)
      for (const actionLabel of ['指派维修人员', '改派人员', '开始维修', '登记完工', '验收通过', '退回返修']) {
        await expect(closedCard.getByRole('button', { name: actionLabel })).toHaveCount(0)
      }

      // M3-E2E-08: Logout & re-login persistence check (proving DB durability, not frontend cache)
      await logoutViaUi(reporter.page)
      await loginViaUi(reporter.page, 'reporterA')
      await openRepairDesk(reporter.page)

      const persistedCard = ticketCardByReference(reporter.page, created.reference)
      await expect(persistedCard).toBeVisible()
      await expect(persistedCard).toContainText('已关闭')
      await expect(persistedCard).toContainText(created.reference)
      await expect(persistedCard).toContainText(techAName)
      await expect(persistedCard).toContainText('5 / 5')
      await expect(persistedCard).toContainText(evaluation)

      await persistedCard.locator('summary', { hasText: '处理记录' }).click()
      for (const stepText of ['提交报修', '派单', '开始维修', '提交完工', '验收通过', completionNote]) {
        await expect(persistedCard).toContainText(stepText)
      }
    } finally {
      await Promise.all([
        closeRoleSession(reporter),
        closeRoleSession(dispatcher),
        closeRoleSession(techA),
      ])
    }
  })

  test('M3-E2E-03 supports acceptance return, rework in IN_PROGRESS, second completion, and full history preservation', async ({
    browser,
  }) => {
    const manifest = loadReadyManifest()
    const techAName = fixtureAccount(manifest, 'technicianA').username
    const reporter = await openRoleSession(browser, 'reporterA')
    const dispatcher = await openRoleSession(browser, 'dispatcher')
    const techA = await openRoleSession(browser, 'technicianA')
    try {
      const created = await createRepairViaUi(
        reporter.page,
        manifest,
        `E2E-03 照明闪烁返修验证 ${manifest.runId.slice(0, 8)}`,
        'm3-e2e-03',
      )
      await assignRepairViaUi(dispatcher.page, created, techAName)
      await startRepairViaUi(techA.page, created)
      await completeRepairViaUi(techA.page, created, '首次紧固线路接头')

      // Return for rework: real state machine transitions AWAITING_ACCEPTANCE -> IN_PROGRESS (cycle+1)
      const returnReason = '靠窗第三排灯管仍偶发闪烁，请更换镇流器'
      const returned = await returnRepairViaUi(reporter.page, created, returnReason)
      expect(returned.status).toBe('IN_PROGRESS')
      expect(returned.canAccept).toBe(false)
      expect(returned.steps.some((step) => step.action === 'RETURNED' && step.note === returnReason)).toBe(true)

      // Technician regains completion permission directly in IN_PROGRESS
      const techTickets = await refreshRepairDesk(techA.page)
      const reworkTicket = techTickets.find((item) => item.id === created.id)
      expect(reworkTicket?.status).toBe('IN_PROGRESS')
      expect(reworkTicket?.canComplete).toBe(true)

      const secondCompleteNote = '已更换镇流器并连续通电观察正常'
      const recompleted = await completeRepairViaUi(techA.page, created, secondCompleteNote)
      expect(recompleted.status).toBe('AWAITING_ACCEPTANCE')

      const closed = await acceptRepairViaUi(reporter.page, created, 4, '返修后照明稳定')
      expect(closed.status).toBe('CLOSED')
      expect(closed.steps.map((step) => step.action)).toEqual([
        'REPORTED',
        'ASSIGNED',
        'STARTED',
        'COMPLETED',
        'RETURNED',
        'COMPLETED',
        'ACCEPTED',
      ])

      const card = ticketCardByReference(reporter.page, created.reference)
      await card.locator('summary', { hasText: '处理记录' }).click()
      await expect(card).toContainText('退回返修')
      await expect(card).toContainText(returnReason)
      await expect(card).toContainText('首次紧固线路接头')
      await expect(card).toContainText(secondCompleteNote)
    } finally {
      await Promise.all([
        closeRoleSession(reporter),
        closeRoleSession(dispatcher),
        closeRoleSession(techA),
      ])
    }
  })

  test('M3-E2E-04 reassigns technician from technicianA to technicianB, revokes old worker access, and retains history', async ({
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
      const created = await createRepairViaUi(
        reporter.page,
        manifest,
        `E2E-04 改派维修员验证 ${manifest.runId.slice(0, 8)}`,
        'm3-e2e-04',
      )
      const firstAssign = await assignRepairViaUi(dispatcher.page, created, techAName, false)
      expect(firstAssign.technician).toBe(techAName)
      expect(firstAssign.status).toBe('ASSIGNED')

      const reassigned = await assignRepairViaUi(dispatcher.page, created, techBName, true)
      expect(reassigned.technician).toBe(techBName)
      expect(reassigned.status).toBe('ASSIGNED')
      await expect(ticketCardByReference(dispatcher.page, created.reference)).toContainText(techBName)

      // Old technicianA loses visibility and protected /start API is rejected
      const techATickets = await refreshRepairDesk(techA.page)
      expect(techATickets.some((item) => item.id === created.id)).toBe(false)
      const unauthorizedStart = await apiPostWithCsrf(techA.page, `/api/repairs/${created.id}/start`, {})
      expect([403, 404]).toContain(unauthorizedStart.status)

      // New technicianB completes the repair and reporterA closes it
      const started = await startRepairViaUi(techB.page, created)
      expect(started.status).toBe('IN_PROGRESS')
      expect(started.technician).toBe(techBName)

      await completeRepairViaUi(techB.page, created, '由改派后的维修人员完成检修')
      const closed = await acceptRepairViaUi(reporter.page, created, 5, '改派处理完成')
      expect(closed.status).toBe('CLOSED')

      const assignSteps = closed.steps.filter((step) => step.action === 'ASSIGNED')
      expect(assignSteps).toHaveLength(2)
      expect(assignSteps[0].note).toContain(techAName)
      expect(assignSteps[1].note).toContain(techBName)
    } finally {
      await Promise.all([
        closeRoleSession(reporter),
        closeRoleSession(dispatcher),
        closeRoleSession(techA),
        closeRoleSession(techB),
      ])
    }
  })

  test('M3-E2E-05 enforces multi-role permission isolation across reporterA, reporterB, dispatcher, techA, and techB', async ({
    browser,
  }) => {
    const manifest = loadReadyManifest()
    const techAName = fixtureAccount(manifest, 'technicianA').username
    const techBName = fixtureAccount(manifest, 'technicianB').username
    const reporterA = await openRoleSession(browser, 'reporterA')
    const reporterB = await openRoleSession(browser, 'reporterB')
    const dispatcher = await openRoleSession(browser, 'dispatcher')
    const techA = await openRoleSession(browser, 'technicianA')
    const techB = await openRoleSession(browser, 'technicianB')
    try {
      const created = await createRepairViaUi(
        reporterA.page,
        manifest,
        `E2E-05 角色权限隔离验证 ${manifest.runId.slice(0, 8)}`,
        'm3-e2e-05',
      )
      await assignRepairViaUi(dispatcher.page, created, techAName, false)

      // reporterB does not see reporterA's ticket and cannot mutate it
      await openRepairDesk(reporterB.page)
      const reporterBTickets = await refreshRepairDesk(reporterB.page)
      expect(reporterBTickets.some((item) => item.id === created.id)).toBe(false)
      expect(
        (await apiPostWithCsrf(reporterB.page, `/api/repairs/${created.id}/start`, {})).status,
      ).toBe(404)
      expect(
        (await apiPostWithCsrf(reporterB.page, `/api/repairs/${created.id}/accept`, { rating: 5, note: 'x' })).status,
      ).toBe(404)

      // dispatcher can see & reassign, but UI hides start/complete/accept and backend rejects with 403
      const dispatcherCard = ticketCardByReference(dispatcher.page, created.reference)
      await expect(dispatcherCard.getByRole('button', { name: '改派人员' })).toBeVisible()
      await expect(dispatcherCard.getByRole('button', { name: '开始维修' })).toHaveCount(0)
      await expect(dispatcherCard.getByRole('button', { name: '验收通过' })).toHaveCount(0)
      expect(
        (await apiPostWithCsrf(dispatcher.page, `/api/repairs/${created.id}/start`, {})).status,
      ).toBe(403)
      expect(
        (await apiPostWithCsrf(dispatcher.page, `/api/repairs/${created.id}/accept`, { rating: 5, note: '' })).status,
      ).toBe(403)

      // unassigned technicianB cannot see or start/complete the ticket
      await openRepairDesk(techB.page)
      expect((await refreshRepairDesk(techB.page)).some((item) => item.id === created.id)).toBe(false)
      expect(
        (await apiPostWithCsrf(techB.page, `/api/repairs/${created.id}/start`, {})).status,
      ).toBe(404)

      // assigned technicianA can start, but cannot assign or accept (403)
      await openRepairDesk(techA.page)
      await refreshRepairDesk(techA.page)
      const techACard = ticketCardByReference(techA.page, created.reference)
      await expect(techACard.getByRole('button', { name: '开始维修' })).toBeVisible()
      await expect(techACard.getByRole('button', { name: '改派人员' })).toHaveCount(0)
      await expect(techACard.getByRole('button', { name: '验收通过' })).toHaveCount(0)
      expect(
        (await apiPostWithCsrf(techA.page, `/api/repairs/${created.id}/assign`, { technician: techBName })).status,
      ).toBe(403)
      expect(
        (await apiPostWithCsrf(techA.page, `/api/repairs/${created.id}/accept`, { rating: 5, note: '' })).status,
      ).toBe(403)

      // reporterA sees their own ticket without dispatch/start buttons
      await refreshRepairDesk(reporterA.page)
      const reporterACard = ticketCardByReference(reporterA.page, created.reference)
      await expect(reporterACard.getByRole('button', { name: '指派维修人员' })).toHaveCount(0)
      await expect(reporterACard.getByRole('button', { name: '开始维修' })).toHaveCount(0)
    } finally {
      await Promise.all([
        closeRoleSession(reporterA),
        closeRoleSession(reporterB),
        closeRoleSession(dispatcher),
        closeRoleSession(techA),
        closeRoleSession(techB),
      ])
    }
  })
})
