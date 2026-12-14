import { readFileSync } from 'node:fs'
import path from 'node:path'

export const fixtureRoles = [
  'reporterA',
  'reporterB',
  'dispatcher',
  'technicianA',
  'technicianB',
  'admin',
  'deptReviewer',
  'venueReviewer',
] as const

export type FixtureRole = (typeof fixtureRoles)[number]

export interface FixtureAccount {
  role: FixtureRole
  username: string
  accountRole: 'STUDENT' | 'STAFF'
  permissions: string[]
}

export interface CampusFixtureManifest {
  schemaVersion: 1
  owner: 'verify-campus-resource-platform-fixture'
  runId: string
  repoRoot: string
  lifecycle: 'READY'
  targetDatabase: {
    host: '127.0.0.1' | 'db'
    port: 5432
    databaseName: 'campus_smoke' | 'campus'
  }
  ownership: {
    token: string
    building: string
    roomId: string
    seatIds: string[]
    usernames: string[]
  }
  accounts: FixtureAccount[]
  room: {
    id: string
    name: string
    department: string
    building: string
    floor: number
    roomNumber: string
    seatIds: string[]
  }
}

function assertNonEmptyString(value: unknown): value is string {
  return typeof value === 'string' && value.trim().length > 0
}

function assertManifest(
  value: unknown,
  environment: NodeJS.ProcessEnv,
): asserts value is CampusFixtureManifest {
  if (!value || typeof value !== 'object') {
    throw new Error('Invalid campus fixture manifest')
  }
  const manifest = value as Partial<CampusFixtureManifest>
  const runId = manifest.runId
  const target = manifest.targetDatabase
  const localTarget =
    target?.host === '127.0.0.1' && target.databaseName === 'campus_smoke'
  const ciTarget =
    environment.CI === 'true' && target?.host === 'db' && target.databaseName === 'campus'
  if (
    manifest.schemaVersion !== 1 ||
    manifest.owner !== 'verify-campus-resource-platform-fixture' ||
    manifest.lifecycle !== 'READY' ||
    typeof runId !== 'string' ||
    !/^[0-9a-f]{32}$/.test(runId) ||
    !assertNonEmptyString(manifest.repoRoot) ||
    target?.port !== 5432 ||
    (!localTarget && !ciTarget)
  ) {
    throw new Error('Invalid campus fixture manifest')
  }
  if (
    !Array.isArray(manifest.accounts) ||
    manifest.accounts.length !== fixtureRoles.length ||
    new Set(manifest.accounts.map((account) => account.role)).size !== fixtureRoles.length ||
    manifest.accounts.some(
      (account) =>
        !fixtureRoles.includes(account.role) ||
        !assertNonEmptyString(account.username) ||
        (account.accountRole !== 'STUDENT' && account.accountRole !== 'STAFF') ||
        !Array.isArray(account.permissions) ||
        account.permissions.some((permission) => !assertNonEmptyString(permission)),
    )
  ) {
    throw new Error('Invalid campus fixture accounts')
  }
  if (
    !manifest.room ||
    !assertNonEmptyString(manifest.room.id) ||
    !assertNonEmptyString(manifest.room.name) ||
    !assertNonEmptyString(manifest.room.department) ||
    !assertNonEmptyString(manifest.room.building) ||
    typeof manifest.room.floor !== 'number' ||
    !Number.isInteger(manifest.room.floor) ||
    !assertNonEmptyString(manifest.room.roomNumber) ||
    !Array.isArray(manifest.room.seatIds) ||
    manifest.room.seatIds.length === 0 ||
    manifest.room.seatIds.some((seatId) => !assertNonEmptyString(seatId))
  ) {
    throw new Error('Invalid campus fixture room')
  }
  const expectedToken = `fixture-${runId.slice(0, 16)}`
  if (
    !manifest.ownership ||
    manifest.ownership.token !== expectedToken ||
    manifest.ownership.building !== manifest.room.building ||
    manifest.ownership.roomId !== manifest.room.id ||
    !Array.isArray(manifest.ownership.seatIds) ||
    manifest.ownership.seatIds.join('\n') !== manifest.room.seatIds.join('\n') ||
    !Array.isArray(manifest.ownership.usernames) ||
    manifest.ownership.usernames.join('\n') !==
      manifest.accounts.map((account) => account.username).join('\n')
  ) {
    throw new Error('Invalid campus fixture ownership')
  }
}

export function loadCampusFixture(
  environment: NodeJS.ProcessEnv = process.env,
): CampusFixtureManifest {
  const manifestPath = environment.CAMPUS_FIXTURE_MANIFEST?.trim()
  if (!manifestPath) {
    throw new Error('CAMPUS_FIXTURE_MANIFEST must point to a READY fixture manifest')
  }
  const value: unknown = JSON.parse(
    readFileSync(path.resolve(manifestPath), 'utf8'),
  )
  assertManifest(value, environment)
  return value
}

export function fixtureAccount(
  manifest: CampusFixtureManifest,
  role: FixtureRole,
): FixtureAccount {
  const account = manifest.accounts.find((candidate) => candidate.role === role)
  if (!account) {
    throw new Error(`Campus fixture role is missing: ${role}`)
  }
  return account
}

export function fixtureCredentials(
  role: FixtureRole,
  environment: NodeJS.ProcessEnv = process.env,
): { username: string; password: string } {
  const manifest = loadCampusFixture(environment)
  const password = environment.CAMPUS_DEMO_PASSWORD
  if (!password) {
    throw new Error('CAMPUS_DEMO_PASSWORD is required for fixture authentication')
  }
  return {
    username: fixtureAccount(manifest, role).username,
    password,
  }
}
