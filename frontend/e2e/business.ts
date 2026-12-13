import { appendFileSync } from 'node:fs'
import path from 'node:path'

export const businessObservationKinds = [
  'repair',
  'roomApplication',
  'reservation',
] as const

export type BusinessObservationKind = (typeof businessObservationKinds)[number]

export interface BusinessObservation {
  kind: BusinessObservationKind
  id: string
  reference: string
  label?: string
}

function safeText(value: string, maximum: number): string {
  const normalized = value.trim()
  if (!normalized || normalized.length > maximum || /[\r\n]/.test(normalized)) {
    throw new Error('Invalid business observation')
  }
  return normalized
}

export function recordBusinessObservation(
  observation: BusinessObservation,
  environment: NodeJS.ProcessEnv = process.env,
): void {
  const output = environment.CAMPUS_BUSINESS_OBSERVATIONS?.trim()
  if (!output) {
    throw new Error('CAMPUS_BUSINESS_OBSERVATIONS must point to a local observation file')
  }
  if (!businessObservationKinds.includes(observation.kind)) {
    throw new Error('Invalid business observation kind')
  }
  const id = safeText(observation.id, 36).toLowerCase()
  if (!/^[0-9a-f]{8}-[0-9a-f]{4}-[1-5][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/.test(id)) {
    throw new Error('Invalid business observation id')
  }
  const record = {
    kind: observation.kind,
    id,
    reference: safeText(observation.reference, 80),
    ...(observation.label ? { label: safeText(observation.label, 80) } : {}),
  }
  appendFileSync(path.resolve(output), `${JSON.stringify(record)}\n`, {
    encoding: 'utf8',
    flag: 'a',
  })
}
