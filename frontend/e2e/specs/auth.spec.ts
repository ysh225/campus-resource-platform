import { expect, test, type BrowserContext } from '@playwright/test'
import {
  attachSanitizedDiagnostics,
  expectCleanDiagnostics,
  expectLoginScreen,
  expectedTabsForPermissions,
  fetchMe,
  loginViaUi,
  logoutViaUi,
  visibleWorkbenchTabs,
  type AccountView,
} from '../auth'
import { fixtureAccount, loadCampusFixture, type FixtureRole } from '../fixture'

// Authentication specs fill disposable passwords and receive Session Cookies / CSRF tokens.
// Disable Playwright trace capture so raw credentials and cookies are never written to trace.zip.
test.use({ trace: 'off' })

const BASE_ORIGIN = 'http://127.0.0.1:5176'

function sorted(values: readonly string[]): string[] {
  return [...values].sort()
}

function expectAccountMatchesFixture(actual: AccountView, role: FixtureRole): void {
  const manifest = loadCampusFixture()
  const expected = fixtureAccount(manifest, role)
  expect(actual.username).toBe(expected.username)
  expect(actual.role).toBe(expected.accountRole)
  expect(actual.department).toBe('CS')
  expect(sorted(actual.permissions)).toEqual(sorted(expected.permissions))
}

test.describe('Authentication E2E (WP-02a-1B)', () => {
  test('AUTH-01 unauthenticated visitor sees login screen and /api/me returns 401', async ({
    browser,
  }) => {
    const context = await browser.newContext()
    try {
      const page = await context.newPage()
      const diagnostics = attachSanitizedDiagnostics(
        page,
        new Map([['/api/me', new Set([401])]]),
      )

      const initialMePromise = page.waitForResponse(
        (response) =>
          response.request().method() === 'GET' && new URL(response.url()).pathname === '/api/me',
      )

      await page.goto('/')
      const initialMe = await initialMePromise
      expect(initialMe.status()).toBe(401)
      expect(await initialMe.json()).toEqual({ message: '请先登录' })

      await expectLoginScreen(page)

      const me = await fetchMe(page)
      expect(me.status).toBe(401)
      expect(me.body).toEqual({ message: '请先登录' })

      expectCleanDiagnostics(diagnostics)
    } finally {
      await context.close()
    }
  })

  test('AUTH-02 valid reporterA credentials establish cookie session and role-scoped workbench', async ({
    browser,
  }) => {
    const context = await browser.newContext()
    try {
      const page = await context.newPage()
      const diagnostics = attachSanitizedDiagnostics(
        page,
        new Map([['/api/me', new Set([401])]]),
      )

      await page.goto('/')
      const exchange = await loginViaUi(page, 'reporterA')
      expect(exchange.loginStatus).toBe(200)
      expect(exchange.loginHasCsrfHeader).toBe(true)
      expect(exchange.loginHasAuthorizationHeader).toBe(false)
      expectAccountMatchesFixture(exchange.account, 'reporterA')

      const me = await fetchMe(page)
      expect(me.status).toBe(200)
      expectAccountMatchesFixture(me.body as unknown as AccountView, 'reporterA')

      const tabs = await visibleWorkbenchTabs(page)
      expect(tabs).toEqual(expectedTabsForPermissions(exchange.account.permissions))
      for (const forbiddenTab of ['角色授权', '操作审计', '教室与座位', '教室签到码', '预约运营']) {
        expect(tabs).not.toContain(forbiddenTab)
      }

      const cookies = await context.cookies(BASE_ORIGIN)
      const sessionCookie = cookies.find((cookie) => cookie.name === 'SESSION')
      expect(sessionCookie).toBeDefined()
      expect(sessionCookie?.httpOnly).toBe(true)
      expect(sessionCookie?.value.length).toBeGreaterThan(0)

      const storageKeys = await page.evaluate(() => ({
        localKeys: Object.keys(window.localStorage),
        sessionKeys: Object.keys(window.sessionStorage),
      }))
      expect(storageKeys.localKeys).toEqual([])
      expect(storageKeys.sessionKeys).toEqual([])

      const logout = await logoutViaUi(page)
      expect(logout.logoutStatus).toBe(204)
      expect(logout.logoutHasCsrfHeader).toBe(true)

      expectCleanDiagnostics(diagnostics)
    } finally {
      await context.close()
    }
  })

  test('AUTH-03 authenticated session persists across full page reload without re-entering credentials', async ({
    browser,
  }) => {
    const context = await browser.newContext()
    try {
      const page = await context.newPage()
      const diagnostics = attachSanitizedDiagnostics(
        page,
        new Map([['/api/me', new Set([401])]]),
      )

      await page.goto('/')
      const exchange = await loginViaUi(page, 'reporterA')

      const restoreMePromise = page.waitForResponse(
        (response) =>
          response.request().method() === 'GET' && new URL(response.url()).pathname === '/api/me',
      )
      await page.reload()
      const restoreMe = await restoreMePromise
      expect(restoreMe.status()).toBe(200)
      expectAccountMatchesFixture((await restoreMe.json()) as AccountView, 'reporterA')

      await expect(page.getByRole('button', { name: '退出登录' })).toBeVisible()
      await expect(page.getByRole('heading', { name: '账号登录' })).toHaveCount(0)
      expect(await visibleWorkbenchTabs(page)).toEqual(
        expectedTabsForPermissions(exchange.account.permissions),
      )

      const logout = await logoutViaUi(page)
      expect(logout.logoutStatus).toBe(204)

      expectCleanDiagnostics(diagnostics)
    } finally {
      await context.close()
    }
  })

  test('AUTH-04 invalid credentials fail cleanly and do not disturb another BrowserContext session', async ({
    browser,
  }) => {
    const manifest = loadCampusFixture()
    const validContext = await browser.newContext()
    const invalidContext = await browser.newContext()
    try {
      const validPage = await validContext.newPage()
      const invalidPage = await invalidContext.newPage()
      const validDiagnostics = attachSanitizedDiagnostics(
        validPage,
        new Map([['/api/me', new Set([401])]]),
      )
      const invalidDiagnostics = attachSanitizedDiagnostics(
        invalidPage,
        new Map([
          ['/api/me', new Set([401])],
          ['/api/login', new Set([401])],
        ]),
      )

      await validPage.goto('/')
      await loginViaUi(validPage, 'reporterA')

      await invalidPage.goto('/')
      await expectLoginScreen(invalidPage)
      await invalidPage.getByLabel('校园账号').fill(fixtureAccount(manifest, 'reporterB').username)
      await invalidPage.getByLabel('密码').fill('Invalid-Disposable-E2E-Only!')

      const failedLoginPromise = invalidPage.waitForResponse(
        (response) =>
          response.request().method() === 'POST' &&
          new URL(response.url()).pathname === '/api/login',
      )
      await invalidPage.getByRole('button', { name: '登录' }).click()
      const failedLogin = await failedLoginPromise
      expect(failedLogin.status()).toBe(401)
      expect(await failedLogin.json()).toEqual({ message: '账号或密码错误' })

      await expect(invalidPage.getByRole('alert')).toHaveText('账号或密码有误，请重新输入。')
      await expectLoginScreen(invalidPage)

      const invalidMe = await fetchMe(invalidPage)
      expect(invalidMe.status).toBe(401)

      const validMe = await fetchMe(validPage)
      expect(validMe.status).toBe(200)
      expectAccountMatchesFixture(validMe.body as unknown as AccountView, 'reporterA')

      await logoutViaUi(validPage)
      expectCleanDiagnostics(validDiagnostics)
      expectCleanDiagnostics(invalidDiagnostics)
    } finally {
      await Promise.all([validContext.close(), invalidContext.close()])
    }
  })

  test('AUTH-05 multiple roles stay isolated across independent BrowserContexts', async ({
    browser,
  }) => {
    const roles: FixtureRole[] = ['reporterA', 'dispatcher', 'technicianA', 'admin']
    const sessions = new Map<
      FixtureRole,
      { context: BrowserContext; page: Awaited<ReturnType<BrowserContext['newPage']>> }
    >()

    try {
      for (const role of roles) {
        const context = await browser.newContext()
        const page = await context.newPage()
        const diagnostics = attachSanitizedDiagnostics(
          page,
          new Map([['/api/me', new Set([401])]]),
        )
        sessions.set(role, { context, page })

        await page.goto('/')
        const exchange = await loginViaUi(page, role)
        expectAccountMatchesFixture(exchange.account, role)

        const tabs = await visibleWorkbenchTabs(page)
        expect(tabs).toEqual(expectedTabsForPermissions(exchange.account.permissions))
        expectCleanDiagnostics(diagnostics)
      }

      for (const role of roles) {
        const entry = sessions.get(role)!
        const me = await fetchMe(entry.page)
        expect(me.status).toBe(200)
        expectAccountMatchesFixture(me.body as unknown as AccountView, role)
      }

      const dispatcherEntry = sessions.get('dispatcher')!
      const dispatcherLogout = await logoutViaUi(dispatcherEntry.page)
      expect(dispatcherLogout.logoutStatus).toBe(204)
      expect((await fetchMe(dispatcherEntry.page)).status).toBe(401)

      for (const remainingRole of ['reporterA', 'technicianA', 'admin'] as const) {
        const entry = sessions.get(remainingRole)!
        const me = await fetchMe(entry.page)
        expect(me.status).toBe(200)
        expectAccountMatchesFixture(me.body as unknown as AccountView, remainingRole)
        await expect(entry.page.getByRole('button', { name: '退出登录' })).toBeVisible()
      }

      for (const remainingRole of ['reporterA', 'technicianA', 'admin'] as const) {
        const entry = sessions.get(remainingRole)!
        await logoutViaUi(entry.page)
      }
    } finally {
      await Promise.all([...sessions.values()].map((entry) => entry.context.close()))
    }
  })

  test('AUTH-06 logout invalidates session, blocks protected endpoints, and survives reload', async ({
    browser,
  }) => {
    const context = await browser.newContext()
    try {
      const page = await context.newPage()
      const diagnostics = attachSanitizedDiagnostics(
        page,
        new Map([['/api/me', new Set([401])]]),
      )

      await page.goto('/')
      await loginViaUi(page, 'technicianB')

      const logout = await logoutViaUi(page)
      expect(logout.logoutStatus).toBe(204)
      expect(logout.logoutHasCsrfHeader).toBe(true)

      expect((await fetchMe(page)).status).toBe(401)
      expect((await page.request.get('/api/repairs')).status()).toBe(401)

      const reloadMePromise = page.waitForResponse(
        (response) =>
          response.request().method() === 'GET' && new URL(response.url()).pathname === '/api/me',
      )
      await page.reload()
      const reloadMe = await reloadMePromise
      expect(reloadMe.status()).toBe(401)
      await expectLoginScreen(page)

      expectCleanDiagnostics(diagnostics)
    } finally {
      await context.close()
    }
  })

  test('AUTH-07 enforces same-origin proxy, Cookie Session, CSRF protection, and role RBAC', async ({
    browser,
  }) => {
    const context = await browser.newContext()
    try {
      const page = await context.newPage()
      const diagnostics = attachSanitizedDiagnostics(
        page,
        new Map([['/api/me', new Set([401])]]),
      )

      await page.goto('/')
      await expectLoginScreen(page)

      // POST /api/login without CSRF token must be rejected by real Spring Security (403).
      const missingCsrfLogin = await page.request.post('/api/login', {
        form: { username: 'unauthenticated-csrf-probe', password: 'not-a-valid-password' },
      })
      expect(missingCsrfLogin.status()).toBe(403)

      const csrfProbe = await page.request.get('/api/csrf')
      expect(csrfProbe.status()).toBe(200)
      const csrfBody = (await csrfProbe.json()) as { headerName?: string; token?: string }
      expect(csrfBody.headerName).toBe('X-CSRF-TOKEN')
      expect(typeof csrfBody.token).toBe('string')
      expect((csrfBody.token ?? '').length).toBeGreaterThan(0)

      // Real UI login must flow through same-origin Vite/Gateway proxy with CSRF + Cookie Session.
      const exchange = await loginViaUi(page, 'reporterB')
      expect(exchange.csrfStatus).toBe(200)
      expect(exchange.csrfOrigin).toBe(BASE_ORIGIN)
      expect(exchange.csrfHeaderName).toBe('X-CSRF-TOKEN')
      expect(exchange.loginStatus).toBe(200)
      expect(exchange.loginOrigin).toBe(BASE_ORIGIN)
      expect(exchange.loginContentType).toContain('application/x-www-form-urlencoded')
      expect(exchange.loginHasCsrfHeader).toBe(true)
      expect(exchange.loginHasAuthorizationHeader).toBe(false)
      expectAccountMatchesFixture(exchange.account, 'reporterB')

      // POST /api/logout without CSRF token must be rejected (403) and keep session active.
      const missingCsrfLogout = await page.request.post('/api/logout')
      expect(missingCsrfLogout.status()).toBe(403)
      expect((await fetchMe(page)).status).toBe(200)

      // STUDENT reporterB must be denied admin-only access catalog (403).
      const adminCatalog = await page.request.get('/api/access/catalog')
      expect(adminCatalog.status()).toBe(403)

      const logout = await logoutViaUi(page)
      expect(logout.logoutStatus).toBe(204)
      expect(logout.logoutHasCsrfHeader).toBe(true)
      expect((await fetchMe(page)).status).toBe(401)

      expectCleanDiagnostics(diagnostics)
    } finally {
      await context.close()
    }
  })
})
