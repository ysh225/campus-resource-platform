import { expect, type Browser, type BrowserContext, type Locator, type Page } from '@playwright/test'
import {
  attachSanitizedDiagnostics,
  expectCleanDiagnostics,
  loginViaUi,
  logoutViaUi,
  type SanitizedDiagnostics,
} from './auth'
import { recordBusinessObservation } from './business'
import { loadCampusFixture, type CampusFixtureManifest, type FixtureRole } from './fixture'

export type RepairStatus =
  | 'REPORTED'
  | 'ASSIGNED'
  | 'IN_PROGRESS'
  | 'AWAITING_ACCEPTANCE'
  | 'CLOSED'

export interface RepairStepView {
  action: string
  actor: string
  at: string
  note: string | null
}

export interface RepairTicketView {
  id: string
  reference: string
  roomId: string
  roomName: string
  building: string | null
  floor: number | null
  roomNumber: string | null
  reporter: string
  technician: string | null
  description: string
  pendingAction?: 'START' | 'ACCEPT' | null
  status: RepairStatus
  reportedAt: string
  deadline: string | null
  rating: number | null
  evaluation: string | null
  steps: RepairStepView[]
  canAssign: boolean
  canStart: boolean
  canComplete: boolean
  canAccept: boolean
}

export interface RoleSession {
  role: FixtureRole
  context: BrowserContext
  page: Page
  diagnostics: SanitizedDiagnostics
}

export async function openRoleSession(
  browser: Browser,
  role: FixtureRole,
  extraAllowedApiErrors: ReadonlyMap<string, ReadonlySet<number>> = new Map(),
): Promise<RoleSession> {
  const allowed = new Map<string, Set<number>>([['/api/me', new Set([401])]])
  for (const [pathname, statuses] of extraAllowedApiErrors) {
    const existing = allowed.get(pathname) ?? new Set<number>()
    for (const status of statuses) existing.add(status)
    allowed.set(pathname, existing)
  }

  const context = await browser.newContext()
  const page = await context.newPage()
  const diagnostics = attachSanitizedDiagnostics(page, allowed)
  await page.goto('/')
  await loginViaUi(page, role)
  return { role, context, page, diagnostics }
}

export async function closeRoleSession(session: RoleSession, logout = true): Promise<void> {
  try {
    if (logout) {
      const logoutButton = session.page.getByRole('button', { name: '退出登录' })
      if ((await logoutButton.count()) > 0 && (await logoutButton.isVisible())) {
        await logoutViaUi(session.page)
      }
    }
    expectCleanDiagnostics(session.diagnostics)
  } finally {
    await session.context.close()
  }
}

export async function openRepairDesk(page: Page): Promise<void> {
  const nav = page.getByRole('navigation', { name: '工作台导航' })
  const repairsTab = nav.getByRole('button', { name: '物业报修' })
  const repairsHeading = page.getByRole('heading', { name: '物业报修' })
  if ((await repairsHeading.count()) === 0 || !(await repairsHeading.isVisible())) {
    const listPromise = page.waitForResponse(
      (response) =>
        response.request().method() === 'GET' && new URL(response.url()).pathname === '/api/repairs',
    )
    await repairsTab.click()
    const listResponse = await listPromise
    expect(listResponse.status()).toBe(200)
  }
  await expect(repairsHeading).toBeVisible()
}

export async function refreshRepairDesk(page: Page): Promise<RepairTicketView[]> {
  const listPromise = page.waitForResponse(
    (response) =>
      response.request().method() === 'GET' && new URL(response.url()).pathname === '/api/repairs',
  )
  await page.getByRole('button', { name: '刷新工单' }).click()
  const response = await listPromise
  expect(response.status()).toBe(200)
  return (await response.json()) as RepairTicketView[]
}

export function ticketCardByReference(page: Page, reference: string): Locator {
  return page.locator('article.ticket').filter({ hasText: reference })
}

export async function createRepairViaUi(
  page: Page,
  manifest: CampusFixtureManifest,
  description: string,
  label: string,
): Promise<RepairTicketView> {
  await openRepairDesk(page)

  const roomsPromise = page.waitForResponse(
    (response) =>
      response.request().method() === 'GET' &&
      new URL(response.url()).pathname === '/api/repairs/rooms',
  )
  await page.getByRole('button', { name: '新建报修' }).click()
  const roomsResponse = await roomsPromise
  expect(roomsResponse.status()).toBe(200)

  await page.getByLabel(/^教学楼/).selectOption(manifest.room.building)
  await page.getByLabel(/^报修教室/).selectOption(manifest.room.id)
  await page.getByLabel(/^故障描述/).fill(description)

  const createPromise = page.waitForResponse(
    (response) =>
      response.request().method() === 'POST' && new URL(response.url()).pathname === '/api/repairs',
  )
  await page.getByRole('button', { name: '提交报修' }).click()
  const createResponse = await createPromise
  expect(createResponse.status()).toBe(201)

  const ticket = (await createResponse.json()) as RepairTicketView
  recordBusinessObservation({
    kind: 'repair',
    id: ticket.id,
    reference: ticket.reference,
    label,
  })

  await expect(page.getByText('报修已提交')).toBeVisible()
  await expect(ticketCardByReference(page, ticket.reference)).toBeVisible()
  return ticket
}

export async function assignRepairViaUi(
  page: Page,
  ticket: Pick<RepairTicketView, 'id' | 'reference'>,
  technicianUsername: string,
  reassign = false,
): Promise<RepairTicketView> {
  await openRepairDesk(page)
  await refreshRepairDesk(page)
  const card = ticketCardByReference(page, ticket.reference)
  await expect(card).toBeVisible()

  const techListPromise = page.waitForResponse(
    (response) =>
      response.request().method() === 'GET' &&
      new URL(response.url()).pathname === `/api/repairs/${ticket.id}/technicians`,
  )
  await card
    .getByRole('button', { name: reassign ? '改派人员' : '指派维修人员' })
    .click()
  const techListResponse = await techListPromise
  expect(techListResponse.status()).toBe(200)

  await card.getByLabel(/^维修人员/).selectOption(technicianUsername)

  const assignPromise = page.waitForResponse(
    (response) =>
      response.request().method() === 'POST' &&
      new URL(response.url()).pathname === `/api/repairs/${ticket.id}/assign`,
  )
  await card.getByRole('button', { name: '确认派单' }).click()
  const assignResponse = await assignPromise
  expect(assignResponse.status()).toBe(200)
  return (await assignResponse.json()) as RepairTicketView
}

export async function startRepairViaUi(
  page: Page,
  ticket: Pick<RepairTicketView, 'id' | 'reference'>,
): Promise<RepairTicketView> {
  await openRepairDesk(page)
  await refreshRepairDesk(page)
  const card = ticketCardByReference(page, ticket.reference)
  await expect(card).toBeVisible()

  await card.getByRole('button', { name: '开始维修' }).click()
  await expect(card.getByText('开工后将暂停本教室预约，并取消受影响的未签到预约。')).toBeVisible()

  const startPromise = page.waitForResponse(
    (response) =>
      response.request().method() === 'POST' &&
      new URL(response.url()).pathname === `/api/repairs/${ticket.id}/start`,
  )
  await card.getByRole('button', { name: '确认开工' }).click()
  const startResponse = await startPromise
  expect(startResponse.status()).toBe(200)
  return (await startResponse.json()) as RepairTicketView
}

export async function completeRepairViaUi(
  page: Page,
  ticket: Pick<RepairTicketView, 'id' | 'reference'>,
  note: string,
): Promise<RepairTicketView> {
  await openRepairDesk(page)
  await refreshRepairDesk(page)
  const card = ticketCardByReference(page, ticket.reference)
  await expect(card).toBeVisible()

  await card.getByRole('button', { name: '登记完工' }).click()
  await card.getByLabel(/^完工说明/).fill(note)

  const completePromise = page.waitForResponse(
    (response) =>
      response.request().method() === 'POST' &&
      new URL(response.url()).pathname === `/api/repairs/${ticket.id}/complete`,
  )
  await card.getByRole('button', { name: '提交完工' }).click()
  const completeResponse = await completePromise
  expect(completeResponse.status()).toBe(200)
  return (await completeResponse.json()) as RepairTicketView
}

export async function returnRepairViaUi(
  page: Page,
  ticket: Pick<RepairTicketView, 'id' | 'reference'>,
  reason: string,
): Promise<RepairTicketView> {
  await openRepairDesk(page)
  await refreshRepairDesk(page)
  const card = ticketCardByReference(page, ticket.reference)
  await expect(card).toBeVisible()

  await card.getByRole('button', { name: '退回返修' }).click()
  await card.getByLabel(/^返修原因/).fill(reason)

  const returnPromise = page.waitForResponse(
    (response) =>
      response.request().method() === 'POST' &&
      new URL(response.url()).pathname === `/api/repairs/${ticket.id}/return`,
  )
  await card.getByRole('button', { name: '确认退回' }).click()
  const returnResponse = await returnPromise
  expect(returnResponse.status()).toBe(200)
  return (await returnResponse.json()) as RepairTicketView
}

export async function acceptRepairViaUi(
  page: Page,
  ticket: Pick<RepairTicketView, 'id' | 'reference'>,
  rating: number,
  evaluation: string,
): Promise<RepairTicketView> {
  await openRepairDesk(page)
  await refreshRepairDesk(page)
  const card = ticketCardByReference(page, ticket.reference)
  await expect(card).toBeVisible()

  await card.getByRole('button', { name: '验收通过' }).click()
  await card.getByLabel(/^验收评分/).selectOption(String(rating))
  await card.getByLabel(/^验收评价（选填）/).fill(evaluation)

  const acceptPromise = page.waitForResponse(
    (response) =>
      response.request().method() === 'POST' &&
      new URL(response.url()).pathname === `/api/repairs/${ticket.id}/accept`,
  )
  await card.getByRole('button', { name: '确认验收' }).click()
  const acceptResponse = await acceptPromise
  expect(acceptResponse.status()).toBe(200)
  return (await acceptResponse.json()) as RepairTicketView
}

export async function apiPostWithCsrf<T>(
  page: Page,
  pathname: string,
  payload?: Record<string, unknown>,
): Promise<{ status: number; body: T | null }> {
  const csrfResponse = await page.request.get('/api/csrf')
  expect(csrfResponse.status()).toBe(200)
  const csrf = (await csrfResponse.json()) as { headerName: string; token: string }
  const response = await page.request.post(pathname, {
    headers: { [csrf.headerName]: csrf.token },
    data: payload,
  })
  const body = (await response.json().catch(() => null)) as T | null
  return { status: response.status(), body }
}

export function loadReadyManifest(): CampusFixtureManifest {
  return loadCampusFixture()
}
