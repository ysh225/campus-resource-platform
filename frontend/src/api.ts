import type { RoomLocation, RoomOption } from './rooms'

export type User = { username: string; displayName: string; department: string; role: string; permissions: string[] }
export type Room = RoomOption & { department: string | null }
export type Outlet = 'FIXED' | 'RAIL' | 'NONE'
export type Seat = RoomLocation & { id: string; roomId: string; roomName: string; label: string; outlet: Outlet }
export type Booking = RoomLocation & {
  id: string; reference: string; seatId: string; roomId: string; roomName: string; seatLabel: string
  date: string; startHour: number; endHour: number; status: 'RESERVED' | 'CHECKED_IN' | 'MISSED' | 'CANCELLED_REPAIR'
  checkInDeadline: string; repairReference: string | null; cancelReason: string | null
}
export type CampusTime = { now: string; date: string; hour: number; minute: number; maxHours: number; fixed: boolean; canBookCurrentHour: boolean }
export type DailyCode = RoomLocation & { roomId: string; roomName: string; date: string; code: string }
export const outlets: Record<Outlet, string> = { FIXED: '固定插座', RAIL: '导轨插座', NONE: '无插座' }
export const hourLabel = (hour: number) => String(hour).padStart(2, '0') + ':00'

export type ApiErrorBody = {
  message?: string
  code?: string
  operation?: 'START' | 'ACCEPT' | 'NOTIFY'
  status?: 'PENDING' | 'RETRYABLE' | 'UNCERTAIN' | 'SUCCEEDED' | 'REJECTED' | 'NEEDS_REVIEW'
  retryable?: boolean
  needsReview?: boolean
  nextRetryAt?: string | null
}

export class ApiError extends Error {
  constructor(public status: number, message: string, public body: ApiErrorBody = {}) {
    super(message)
  }
}

async function send(path: string, init: RequestInit = {}): Promise<Response> {
  const response = await fetch((window.location.pathname.startsWith('/test/') ? '/test/api' : '/api') + path, { credentials: 'same-origin', ...init })
  if (!response.ok) {
    const body = await response.json().catch(() => null)
    if (response.status === 401 && path !== '/me' && path !== '/login') {
      window.dispatchEvent(new Event('session-expired'))
    }
    throw new ApiError(response.status, body?.message || (
      response.status === 401 ? '请重新登录。' :
      response.status === 403 ? '当前账号没有这项操作权限。' :
      '服务暂时不可用，请稍后重试。'
    ), body ?? {})
  }
  return response
}

export async function request<T>(path: string): Promise<T> {
  return (await send(path)).json()
}

async function sendChange(path: string, method: 'POST' | 'PUT' | 'DELETE', payload?: object | URLSearchParams): Promise<Response> {
  const csrf = await request<{ headerName: string; token: string }>('/csrf')
  const headers: Record<string, string> = { [csrf.headerName]: csrf.token }
  const form = payload instanceof URLSearchParams
  if (payload && !form) headers['Content-Type'] = 'application/json'
  return send(path, { method, headers, body: form ? payload : JSON.stringify(payload) })
}

export async function post<T>(path: string, payload: object | URLSearchParams): Promise<T> {
  return (await sendChange(path, 'POST', payload)).json()
}

export async function endSession() {
  await sendChange('/logout', 'POST')
}

export function explain(error: unknown) {
  return error instanceof ApiError ? error.message : '连接失败，请检查网络后重试。'
}

export async function change(path: string, method: 'POST' | 'PUT' | 'DELETE', payload?: object) {
  await sendChange(path, method, payload)
}
export function campusDate(now = new Date()) {
  return new Intl.DateTimeFormat('sv-SE', {timeZone:'Asia/Shanghai', year:'numeric', month:'2-digit', day:'2-digit'}).format(now)
}
export function campusTimestamp(value: string) {
  return new Intl.DateTimeFormat('zh-CN', {timeZone:'Asia/Shanghai', dateStyle:'short', timeStyle:'short', hour12:false}).format(new Date(value))
}
