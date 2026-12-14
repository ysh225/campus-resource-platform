import { defineConfig, devices } from '@playwright/test'

const UI_BASE_URL = 'http://127.0.0.1:5176/'

function resolveBaseURL() {
  const raw = process.env.PLAYWRIGHT_BASE_URL?.trim() || UI_BASE_URL
  let url: URL
  try {
    url = new URL(raw)
  } catch {
    throw new Error(`PLAYWRIGHT_BASE_URL must be ${UI_BASE_URL}`)
  }
  const valid =
    url.protocol === 'http:' &&
    url.hostname === '127.0.0.1' &&
    url.port === '5176' &&
    url.pathname === '/' &&
    url.search === '' &&
    url.hash === '' &&
    url.username === '' &&
    url.password === ''
  if (!valid) {
    throw new Error(`PLAYWRIGHT_BASE_URL must be ${UI_BASE_URL}`)
  }
  return url.origin
}

export default defineConfig({
  testDir: './e2e/specs',
  testIgnore:
    process.env.CAMPUS_ENABLE_FAULT_E2E === 'true'
      ? []
      : ['**/repair-recovery.spec.ts', '**/repair-failure-contracts.spec.ts'],
  fullyParallel: false,
  workers: 1,
  forbidOnly: Boolean(process.env.CI),
  retries: 0,
  timeout: 30_000,
  expect: { timeout: 5_000 },
  outputDir: 'test-results',
  reporter: process.env.CI
    ? [['line']]
    : [
        ['list'],
        ['html', { outputFolder: 'playwright-report', open: 'never' }],
      ],
  use: {
    baseURL: resolveBaseURL(),
    trace: 'off',
    screenshot: 'only-on-failure',
    video: 'off',
  },
  projects: [
    {
      name: 'chromium',
      use: { ...devices['Desktop Chrome'] },
    },
  ],
})
