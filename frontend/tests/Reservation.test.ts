// @vitest-environment happy-dom

import { enableAutoUnmount, flushPromises, mount } from '@vue/test-utils'
import { afterEach, expect, it, vi } from 'vitest'
import App from '../src/App.vue'
import { post, request } from '../src/api'

vi.mock('../src/api', async importOriginal => ({
  ...await importOriginal<typeof import('../src/api')>(),
  request: vi.fn(),
  post: vi.fn(),
}))
enableAutoUnmount(afterEach)
afterEach(() => vi.clearAllMocks())

const rooms = [1, 2, 3, 4].map(n => ({
  id: 'room-' + n, name: '自习室' + n, building: n === 4 ? '图书馆' : '教学楼A',
  floor: 2, roomNumber: '20' + n,
}))

async function openWorkbench(...permissions: string[]) {
  vi.mocked(request).mockImplementation(async path => {
    if (path === '/me') return { username: 'test', permissions }
    if (path === '/rooms/time') return { date: '2026-12-07', hour: 9, maxHours: 4 }
    if (path === '/room-applications/rooms' || path === '/rooms') return rooms
    return []
  })
  const app = mount(App, { global: { stubs: { RepairDesk: true } } })
  await flushPromises()
  return app
}

it('defaults to seats, keeps a room draft across switches and submits the chosen card', async () => {
  const app = await openWorkbench('SEAT_BOOK', 'ROOM_APPLY')
  expect(app.findAll('.tabs button').map(b => b.text())).toEqual(['预约', '我的预约', '物业报修'])
  const [seat, room] = app.findAll('.reservation-modes button')
  expect(seat.attributes('aria-pressed')).toBe('true')
  expect(request).not.toHaveBeenCalledWith('/room-applications/rooms')
  await room.trigger('click')
  await flushPromises()
  expect(room.attributes('aria-pressed')).toBe('true')
  expect(app.get('legend').text()).toBe('申请教室')
  const cards = app.findAll('input[type=radio]')
  expect(cards).toHaveLength(3)
  await cards[1].setValue()
  await app.get('textarea').setValue('课程讨论')
  await seat.trigger('click')
  await room.trigger('click')
  await app.get('form').trigger('submit')
  expect(post).toHaveBeenCalledWith('/room-applications', expect.objectContaining({
    roomId: 'room-2', purpose: '课程讨论',
  }))
})

it('shows only the current page and updates the selection when filtering', async () => {
  const app = await openWorkbench('ROOM_APPLY')
  expect(app.find('.reservation-modes').exists()).toBe(false)
  await app.findAll('.room-pages button')[1].trigger('click')
  expect(app.findAll('.room-card')).toHaveLength(1)
  expect(app.get('.room-card').text()).toContain('图书馆 2楼 204')
  expect(app.get('input:checked').attributes('value')).toBe('room-4')
  await app.get('.building-field select').setValue('教学楼A')
  expect(app.findAll('.room-card')).toHaveLength(3)
  expect(app.get('input:checked').attributes('value')).toBe('room-1')
  expect(app.find('.room-pages').exists()).toBe(false)
})

it.each(['DEPT_APPROVE', 'VENUE_APPROVE'])('opens the review queue directly for %s', async permission => {
  const app = await openWorkbench(permission)
  expect(app.text()).toContain('审批工作台')
  expect(app.find('form').exists()).toBe(false)
  expect(request).not.toHaveBeenCalledWith('/rooms')
  expect(request).not.toHaveBeenCalledWith('/room-applications/rooms')
})

it('keeps seat-only and unrelated permissions separate', async () => {
  const seats = await openWorkbench('SEAT_BOOK')
  expect(seats.get('h1').text()).toBe('座位预约')
  expect(seats.find('.reservation-modes').exists()).toBe(false)
  const repairs = await openWorkbench('REPAIR_DISPATCH')
  expect(repairs.get('.tabs').text()).toBe('物业报修')
})
