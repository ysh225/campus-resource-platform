import { expect, type Page } from '@playwright/test'
import { fixtureCredentials, type FixtureRole } from './fixture'

export interface AccountView {
  username: string
  displayName: string
  department: string
  role: 'STUDENT' | 'STAFF' | 'ROOM_ADMIN'
  permissions: string[]
}

export interface SanitizedAuthExchange {
  csrfStatus: number
  csrfHeaderName: string
  csrfOrigin: string
  loginStatus: number
  loginOrigin: string
  loginContentType: string
  loginHasCsrfHeader: boolean
  loginHasAuthorizationHeader: boolean
  account: AccountView
}

export interface SanitizedDiagnostics {
  pageErrors: string[]
  consoleErrors: string[]
  unexpectedApiFailures: string[]
}

export function expectedTabsForPermissions(permissions: readonly string[]): string[] {
  const allowed: string[] = []
  if (permissions.includes('SEAT_BOOK')) {
    allowed.push('座位预约', '我的预约')
  }
  if (permissions.includes('ROOM_MANAGE')) {
    allowed.push('教室签到码', '教室与座位')
  }
  if (permissions.includes('OPERATIONS_READ') || permissions.includes('SETTINGS_MANAGE')) {
    allowed.push('预约运营')
  }
  if (
    permissions.includes('ROOM_APPLY') ||
    permissions.includes('DEPT_APPROVE') ||
    permissions.includes('VENUE_APPROVE')
  ) {
    allowed.push('整教室预约')
  }
  if (permissions.includes('AUTH_MANAGE')) {
    allowed.push('角色授权')
  }
  if (permissions.includes('AUDIT_READ')) {
    allowed.push('操作审计')
  }
  allowed.push('物业报修')
  return allowed
}

export function attachSanitizedDiagnostics(
  page: Page,
  allowedErrorStatuses: ReadonlyMap<string, ReadonlySet<number>> = new Map(),
): SanitizedDiagnostics {
  const diagnostics: SanitizedDiagnostics = {
    pageErrors: [],
    consoleErrors: [],
    unexpectedApiFailures: [],
  }

  page.on('pageerror', (error) => {
    diagnostics.pageErrors.push(error.name || 'PageError')
  })

  page.on('console', (message) => {
    if (message.type() !== 'error') {
      return
    }
    const text = message.text()
    if (/Failed to load resource: the server responded with a status of (401|403)\b/.test(text)) {
      return
    }
    diagnostics.consoleErrors.push(text.slice(0, 160))
  })

  page.on('response', (response) => {
    const url = new URL(response.url())
    if (!url.pathname.startsWith('/api/')) {
      return
    }
    const status = response.status()
    if (status < 400) {
      return
    }
    const allowed = allowedErrorStatuses.get(url.pathname)
    if (allowed?.has(status)) {
      return
    }
    diagnostics.unexpectedApiFailures.push(`${response.request().method()} ${url.pathname} -> ${status}`)
  })

  return diagnostics
}

export function expectCleanDiagnostics(diagnostics: SanitizedDiagnostics): void {
  expect(diagnostics.pageErrors, 'Expected no uncaught page errors').toEqual([])
  expect(diagnostics.consoleErrors, 'Expected no unexpected console errors').toEqual([])
  expect(diagnostics.unexpectedApiFailures, 'Expected no unexpected API error responses').toEqual([])
}

export async function expectLoginScreen(page: Page): Promise<void> {
  await expect(page.getByRole('heading', { name: '账号登录' })).toBeVisible()
  await expect(page.getByLabel('校园账号')).toBeVisible()
  await expect(page.getByLabel('密码')).toBeVisible()
  await expect(page.getByRole('button', { name: '登录' })).toBeVisible()
  await expect(page.getByRole('navigation', { name: '工作台导航' })).toHaveCount(0)
  await expect(page.getByRole('button', { name: '退出登录' })).toHaveCount(0)
}

export async function visibleWorkbenchTabs(page: Page): Promise<string[]> {
  const nav = page.getByRole('navigation', { name: '工作台导航' })
  await expect(nav).toBeVisible()
  const labels = await nav.getByRole('button').allTextContents()
  return labels.map((label) => label.trim())
}

export async function fetchMe(
  page: Page,
): Promise<{ status: number; body: Record<string, unknown> | null }> {
  const response = await page.request.get('/api/me')
  const body = (await response.json().catch(() => null)) as Record<string, unknown> | null
  return { status: response.status(), body }
}

export async function enterPasswordWithoutReportLeak(page: Page, password: string): Promise<void> {
  const passwordInput = page.getByLabel('密码')
  await passwordInput.click()
  // Use locator.evaluate so Playwright's HTML reporter logs only the locator action
  // and never embeds the plaintext password argument into report step titles.
  await passwordInput.evaluate((element, secret) => {
    const input = element as HTMLInputElement
    const descriptor = Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, 'value')
    descriptor?.set?.call(input, secret)
    input.dispatchEvent(new Event('input', { bubbles: true }))
    input.dispatchEvent(new Event('change', { bubbles: true }))
  }, password)
}

export async function loginViaUi(page: Page, role: FixtureRole): Promise<SanitizedAuthExchange> {
  const credentials = fixtureCredentials(role)
  await expectLoginScreen(page)
  await page.getByLabel('校园账号').fill(credentials.username)
  await enterPasswordWithoutReportLeak(page, credentials.password)

  const csrfPromise = page.waitForResponse(
    (response) =>
      response.request().method() === 'GET' && new URL(response.url()).pathname === '/api/csrf',
  )
  const loginPromise = page.waitForResponse(
    (response) =>
      response.request().method() === 'POST' && new URL(response.url()).pathname === '/api/login',
  )

  await page.getByRole('button', { name: '登录' }).click()

  const [csrfResponse, loginResponse] = await Promise.all([csrfPromise, loginPromise])
  const csrfPayload = (await csrfResponse.json()) as { headerName?: string; token?: string }
  const loginRequest = loginResponse.request()
  const loginHeaders = loginRequest.headers()
  const headerKey = (csrfPayload.headerName || 'X-CSRF-TOKEN').toLowerCase()
  const account = (await loginResponse.json()) as AccountView

  await expect(page.getByRole('button', { name: '退出登录' })).toBeVisible()
  await expect(page.getByRole('navigation', { name: '工作台导航' })).toBeVisible()

  return {
    csrfStatus: csrfResponse.status(),
    csrfHeaderName: csrfPayload.headerName ?? '',
    csrfOrigin: new URL(csrfResponse.url()).origin,
    loginStatus: loginResponse.status(),
    loginOrigin: new URL(loginResponse.url()).origin,
    loginContentType: loginHeaders['content-type'] ?? '',
    loginHasCsrfHeader: typeof loginHeaders[headerKey] === 'string' && loginHeaders[headerKey].length > 0,
    loginHasAuthorizationHeader: typeof loginHeaders['authorization'] === 'string',
    account,
  }
}

export async function logoutViaUi(page: Page): Promise<{
  logoutStatus: number
  logoutHasCsrfHeader: boolean
}> {
  const logoutPromise = page.waitForResponse(
    (response) =>
      response.request().method() === 'POST' && new URL(response.url()).pathname === '/api/logout',
  )

  await page.getByRole('button', { name: '退出登录' }).click()
  const logoutResponse = await logoutPromise
  const logoutHeaders = logoutResponse.request().headers()
  await expectLoginScreen(page)

  return {
    logoutStatus: logoutResponse.status(),
    logoutHasCsrfHeader:
      typeof logoutHeaders['x-csrf-token'] === 'string' && logoutHeaders['x-csrf-token'].length > 0,
  }
}
