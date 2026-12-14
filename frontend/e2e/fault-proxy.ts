import { execFileSync } from 'node:child_process'
import { randomUUID } from 'node:crypto'
import { readFileSync, unlinkSync } from 'node:fs'
import { tmpdir } from 'node:os'
import path from 'node:path'
import type { CampusFixtureManifest } from './fixture'

export interface FaultProxyHandle {
  action: 'Enable'
  runId: string
  proxyPid: number
  controlUrl: string
  controlToken: string
  stoppedRepairPid: number
  restartedRepairPid: number
  seatProxyPort: number
  approvalProxyPort: number
  ready: boolean
}

export interface FaultProxyDisableResult {
  action: 'Disable'
  runId: string
  stoppedProxyPid: number | null
  stoppedRepairPid: number | null
  restoredRepairPid: number
  ready: boolean
}

export interface RepairCommandRowSnapshot {
  operation: 'START' | 'ACCEPT' | 'NOTIFY'
  status: string
  attemptCount: number
  lastHttpStatus: number | null
  lastErrorCode: string | null
  everUncertain: boolean
  completed: boolean
  hasReviewSince: boolean
}

export interface RepairCommandDbSnapshot {
  orderStatus: string | null
  reference: string | null
  stepCount: number
  stepActions: string[]
  commands: RepairCommandRowSnapshot[]
  repairBlockCount: number
  repairBlockRoomId: string | null
  repairBlockReleased: boolean
  fencingActive: boolean
  affectedApplicationIds: string[]
  cancelledReservationCount: number
  notifyOutboxCount: number
  notifyOutboxDistinctPairs: number
  commandReviewedAuditCount: number
}

export type FaultRuleMode =
  | 'drop_after_commit'
  | 'malformed_after_commit'
  | 'delay_after_commit'
  | 'status_override'
  | 'reset_before_forward'

export interface FaultRuleInput {
  id?: string
  target: 'seat' | 'approval'
  method: 'GET' | 'PUT' | 'POST' | 'DELETE'
  pathIncludes: string
  pathEndsWith?: string
  mode: FaultRuleMode
  maxHits?: number
  statusCode?: number
  responseBody?: Record<string, unknown> | string
  retryAfter?: string
  delayMs?: number
}

export interface FaultProxyEvent {
  seq: number
  ts: string
  target: 'seat' | 'approval'
  method: string
  path: string
  ruleId: string | null
  mode: string | null
  upstreamStatus: number | null
  action: string
}

function resolveProxyEnv(manifest: CampusFixtureManifest): {
  statePath: string
  scriptPath: string
} {
  if (process.platform !== 'win32') {
    throw new Error('Fault proxy E2E is supported only on the Windows verification host')
  }
  if (process.env.CAMPUS_ENABLE_FAULT_E2E !== 'true') {
    throw new Error('CAMPUS_ENABLE_FAULT_E2E=true is required for fault proxy tests')
  }
  if (process.env.CAMPUS_FAULT_INJECTION !== 'true') {
    throw new Error('CAMPUS_FAULT_INJECTION=true is required for fault proxy injection')
  }
  const statePath = process.env.CAMPUS_FAULT_STATE_PATH?.trim()
  if (!statePath) {
    throw new Error('CAMPUS_FAULT_STATE_PATH must point to the active verification state.json')
  }
  const expectedRunId = process.env.CAMPUS_FAULT_EXPECTED_RUN_ID?.trim()
  if (expectedRunId && expectedRunId !== manifest.runId) {
    throw new Error('CAMPUS_FAULT_EXPECTED_RUN_ID does not match fixture manifest runId')
  }
  const scriptPath = path.join(
    manifest.repoRoot,
    '.codex',
    'skills',
    'verify-campus-resource-platform',
    'scripts',
    'fault-proxy.ps1',
  )
  return { statePath, scriptPath }
}

function runProxyScript<T>(
  manifest: CampusFixtureManifest,
  args: string[],
  timeoutMs: number,
): T {
  const { scriptPath } = resolveProxyEnv(manifest)
  const outputPath = path.join(tmpdir(), `campus-fault-proxy-${randomUUID()}.json`)
  try {
    execFileSync(
      'powershell.exe',
      [
        '-NoProfile',
        '-NonInteractive',
        '-ExecutionPolicy',
        'Bypass',
        '-File',
        scriptPath,
        ...args,
        '-OutputJsonPath',
        outputPath,
      ],
      {
        cwd: manifest.repoRoot,
        timeout: timeoutMs,
        stdio: 'ignore',
      },
    )
    return JSON.parse(readFileSync(outputPath, 'utf8').trim()) as T
  } finally {
    try {
      unlinkSync(outputPath)
    } catch {
      // Ignore cleanup errors if the script failed before writing output.
    }
  }
}

export function enableRepairFaultProxy(manifest: CampusFixtureManifest): FaultProxyHandle {
  if (process.env.CAMPUS_ALLOW_DB_WRITES !== 'true') {
    throw new Error('CAMPUS_ALLOW_DB_WRITES=true is required to restart owned repair service with proxy')
  }
  const { statePath } = resolveProxyEnv(manifest)
  return runProxyScript<FaultProxyHandle>(
    manifest,
    [
      '-Action',
      'Enable',
      '-Root',
      manifest.repoRoot,
      '-StatePath',
      statePath,
      '-ExpectedRunId',
      manifest.runId,
      '-AllowFaultInjection',
      '-AllowDatabaseWrites',
    ],
    150_000,
  )
}

export function disableRepairFaultProxy(manifest: CampusFixtureManifest): FaultProxyDisableResult {
  if (process.env.CAMPUS_ALLOW_DB_WRITES !== 'true') {
    throw new Error('CAMPUS_ALLOW_DB_WRITES=true is required to restore owned repair service')
  }
  const { statePath } = resolveProxyEnv(manifest)
  return runProxyScript<FaultProxyDisableResult>(
    manifest,
    [
      '-Action',
      'Disable',
      '-Root',
      manifest.repoRoot,
      '-StatePath',
      statePath,
      '-ExpectedRunId',
      manifest.runId,
      '-AllowFaultInjection',
      '-AllowDatabaseWrites',
    ],
    150_000,
  )
}

export function inspectRepairCommandDb(
  manifest: CampusFixtureManifest,
  ticketId: string,
): RepairCommandDbSnapshot {
  const { statePath } = resolveProxyEnv(manifest)
  return runProxyScript<RepairCommandDbSnapshot>(
    manifest,
    [
      '-Action',
      'Inspect',
      '-Root',
      manifest.repoRoot,
      '-StatePath',
      statePath,
      '-ExpectedRunId',
      manifest.runId,
      '-TicketId',
      ticketId,
    ],
    20_000,
  )
}

function assertLoopbackControl(handle: FaultProxyHandle): string {
  const url = new URL(handle.controlUrl)
  if (url.protocol !== 'http:' || url.hostname !== '127.0.0.1' || url.port !== '18194') {
    throw new Error('Fault proxy control URL must be http://127.0.0.1:18194')
  }
  return url.origin
}

export async function addFaultRule(
  handle: FaultProxyHandle,
  rule: FaultRuleInput,
): Promise<{ id: string }> {
  const origin = assertLoopbackControl(handle)
  const response = await fetch(`${origin}/rules`, {
    method: 'POST',
    headers: {
      'Content-Type': 'application/json',
      'X-Fault-Control-Token': handle.controlToken,
    },
    body: JSON.stringify(rule),
  })
  if (!response.ok) {
    throw new Error(`Failed to add fault rule: HTTP ${response.status}`)
  }
  return (await response.json()) as { id: string }
}

export async function clearFaultRules(handle: FaultProxyHandle): Promise<void> {
  const origin = assertLoopbackControl(handle)
  const response = await fetch(`${origin}/rules`, {
    method: 'DELETE',
    headers: { 'X-Fault-Control-Token': handle.controlToken },
  })
  if (!response.ok) {
    throw new Error(`Failed to clear fault rules: HTTP ${response.status}`)
  }
}

export async function getFaultEvents(handle: FaultProxyHandle): Promise<FaultProxyEvent[]> {
  const origin = assertLoopbackControl(handle)
  const response = await fetch(`${origin}/events`, {
    method: 'GET',
    headers: { 'X-Fault-Control-Token': handle.controlToken },
  })
  if (!response.ok) {
    throw new Error(`Failed to query fault events: HTTP ${response.status}`)
  }
  const payload = (await response.json()) as { events: FaultProxyEvent[] }
  return payload.events
}

export async function clearFaultEvents(handle: FaultProxyHandle): Promise<void> {
  const origin = assertLoopbackControl(handle)
  const response = await fetch(`${origin}/events`, {
    method: 'DELETE',
    headers: { 'X-Fault-Control-Token': handle.controlToken },
  })
  if (!response.ok) {
    throw new Error(`Failed to clear fault events: HTTP ${response.status}`)
  }
}
