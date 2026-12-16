import type { RoomLocation, RoomOption } from '../rooms'

export type OpenRoom = RoomOption & { openHour: number; closeHour: number; weekdays: number[] }
type State = 'DEPT_PENDING' | 'VENUE_PENDING' | 'FINALIZING' | 'APPROVED' | 'REJECTED' | 'EXPIRED'
type Step = { action: string; actor: string; at: string; reason: string | null }
export type Application = RoomLocation & {
  id: string
  reference: string
  roomId: string
  roomName: string
  applicant: string
  department: string
  date: string
  startHour: number
  endHour: number
  purpose: string
  status: State
  deadline: string
  reason: string | null
  canReview: boolean
  steps: Step[]
}

export function isOpenDay(room: OpenRoom, date: string) {
  return room.weekdays.includes(new Date(date + 'T00:00:00Z').getUTCDay() || 7)
}

export function openingHours(room: OpenRoom, date: string, now: number) {
  if (!date || !isOpenDay(room, date)) return []
  const midnight = Date.parse(date + 'T00:00:00+08:00')
  return Array.from({ length: room.closeHour - room.openHour }, (_, i) => room.openHour + i)
    .filter(hour => midnight + hour * 3600000 > now)
}

export function followingOpenDate(room: OpenRoom, date: string) {
  const midnight = Date.parse(date + 'T00:00:00Z')
  if (!Number.isFinite(midnight)) return ''
  for (let offset = 1; offset <= 7; offset++) {
    const day = new Date(midnight + offset * 86400000).toISOString().slice(0, 10)
    if (isOpenDay(room, day)) return day
  }
  return ''
}
