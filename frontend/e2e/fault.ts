import { execFileSync } from 'node:child_process'
import { randomUUID } from 'node:crypto'
import { readFileSync, unlinkSync } from 'node:fs'
import { tmpdir } from 'node:os'
import path from 'node:path'
import type { CampusFixtureManifest } from './fixture'

export interface SeatFaultStopResult {
  action: 'Stop'
  service: 'seat'
  runId: string
  stoppedPid: number
  port: number
  remainingProcessCount: number
}

export interface SeatFaultStartResult {
  action: 'Start'
  service: 'seat'
  runId: string
  startedPid: number
  port: number
  ready: boolean
  processCount: number
}

export interface RepairFaultDbSnapshot {
  orderStatus: string | null
  reference: string | null
  stepCount: number
  stepActions: string[]
  commandCount: number
  pendingCommandCount: number
  startCommandExists: boolean
  startCommandCompleted: boolean
  repairBlockCount: number
  repairBlockReleased: boolean
  cancelledReservationCount: number
}

export interface ServiceHealthProbe {
  url: string
  ok: boolean
  status: number | null
  bodyStatus: string | null
  error: string | null
}

function resolveFaultEnv(manifest: CampusFixtureManifest): {
  statePath: string
  scriptPath: string
} {
  if (process.platform !== 'win32') {
    throw new Error('Fault recovery E2E is supported only on the Windows verification host')
  }
  if (process.env.CAMPUS_ENABLE_FAULT_E2E !== 'true') {
    throw new Error('CAMPUS_ENABLE_FAULT_E2E=true is required for fault recovery tests')
  }
  if (process.env.CAMPUS_FAULT_INJECTION !== 'true') {
    throw new Error('CAMPUS_FAULT_INJECTION=true is required for fault injection')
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
    'fault-seat.ps1',
  )
  return { statePath, scriptPath }
}

function runFaultScript<T>(
  manifest: CampusFixtureManifest,
  args: string[],
  timeoutMs: number,
): T {
  const { scriptPath } = resolveFaultEnv(manifest)
  const outputPath = path.join(tmpdir(), `campus-fault-result-${randomUUID()}.json`)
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

export function stopOwnedSeatService(manifest: CampusFixtureManifest): SeatFaultStopResult {
  const { statePath } = resolveFaultEnv(manifest)
  return runFaultScript<SeatFaultStopResult>(
    manifest,
    [
      '-Action',
      'Stop',
      '-Root',
      manifest.repoRoot,
      '-StatePath',
      statePath,
      '-ExpectedRunId',
      manifest.runId,
      '-AllowFaultInjection',
    ],
    30_000,
  )
}

export function startOwnedSeatService(manifest: CampusFixtureManifest): SeatFaultStartResult {
  if (process.env.CAMPUS_ALLOW_DB_WRITES !== 'true') {
    throw new Error('CAMPUS_ALLOW_DB_WRITES=true is required to restart owned seat service')
  }
  const { statePath } = resolveFaultEnv(manifest)
  return runFaultScript<SeatFaultStartResult>(
    manifest,
    [
      '-Action',
      'Start',
      '-Root',
      manifest.repoRoot,
      '-StatePath',
      statePath,
      '-ExpectedRunId',
      manifest.runId,
      '-AllowFaultInjection',
      '-AllowDatabaseWrites',
    ],
    120_000,
  )
}

export function inspectRepairFaultDb(
  manifest: CampusFixtureManifest,
  ticketId: string,
): RepairFaultDbSnapshot {
  const { statePath } = resolveFaultEnv(manifest)
  return runFaultScript<RepairFaultDbSnapshot>(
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

export async function probeLoopbackHealth(url: string): Promise<ServiceHealthProbe> {
  const parsed = new URL(url)
  if (parsed.hostname !== '127.0.0.1') {
    throw new Error('Health probe is strictly restricted to 127.0.0.1')
  }
  const controller = new AbortController()
  const timer = setTimeout(() => controller.abort(), 3_000)
  try {
    const response = await fetch(url, { signal: controller.signal })
    const json = (await response.json().catch(() => null)) as { status?: string } | null
    return {
      url,
      ok: response.ok,
      status: response.status,
      bodyStatus: typeof json?.status === 'string' ? json.status : null,
      error: null,
    }
  } catch (error) {
    return {
      url,
      ok: false,
      status: null,
      bodyStatus: null,
      error: error instanceof Error ? error.name : 'FetchError',
    }
  } finally {
    clearTimeout(timer)
  }
}
