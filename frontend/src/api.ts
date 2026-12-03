export type User = { username: string; displayName: string; department: string; role: 'STUDENT' | 'ROOM_ADMIN' }
export type Room = { id: string; name: string; department: string | null }
export type Outlet = 'FIXED' | 'RAIL' | 'NONE'
export type Seat = { id: string; roomId: string; roomName: string; label: string; outlet: Outlet }
export type Booking = {
  id: string; seatId: string; roomId: string; roomName: string; seatLabel: string
  date: string; startHour: number; endHour: number; status: 'RESERVED' | 'CHECKED_IN'
}
export type CampusTime = { now: string; date: string; hour: number; minute: number; maxHours: number; fixed: boolean; canBookCurrentHour: boolean }
export type DailyCode = { roomId: string; roomName: string; date: string; code: string }
export const outlets: Record<Outlet, string> = { FIXED: '固定插座', RAIL: '导轨插座', NONE: '无插座' }
export const hourLabel = (hour: number) => String(hour).padStart(2, '0') + ':00'

export class ApiError extends Error {
  constructor(public status: number, message: string) { super(message) }
}

async function send(path: string, init: RequestInit = {}): Promise<Response> {
  const response = await fetch('/api' + path, { credentials: 'same-origin', ...init })
  if (!response.ok) {
    const body = await response.json().catch(() => null)
    if (response.status === 401 && path !== '/me' && path !== '/login') {
      window.dispatchEvent(new Event('session-expired'))
    }
    throw new ApiError(response.status, body?.message || (
      response.status === 401 ? '请重新登录。' :
      response.status === 403 ? '当前账号没有这项操作权限。' :
      '服务暂时不可用，请稍后重试。'
    ))
  }
  return response
}

export async function request<T>(path: string): Promise<T> {
  return (await send(path)).json()
}

async function sendPost(path: string, payload?: object | URLSearchParams): Promise<Response> {
  const csrf = await request<{ headerName: string; token: string }>('/csrf')
  const headers: Record<string, string> = { [csrf.headerName]: csrf.token }
  const form = payload instanceof URLSearchParams
  if (payload && !form) headers['Content-Type'] = 'application/json'
  return send(path, { method: 'POST', headers, body: form ? payload : JSON.stringify(payload) })
}

export async function post<T>(path: string, payload: object | URLSearchParams): Promise<T> {
  return (await sendPost(path, payload)).json()
}

export async function endSession() {
  await sendPost('/logout')
}

export function explain(error: unknown) {
  return error instanceof ApiError ? error.message : '连接失败，请检查网络后重试。'
}
