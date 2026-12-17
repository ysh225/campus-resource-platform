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
  openHour: 8, closeHour: 22, weekdays: [1,2,3,4,5,6,7], floor: 2, roomNumber: '20' + n,
}))

async function openWorkbench(...permissions: string[]) {
  vi.mocked(request).mockImplementation(async path => {
    if (path === '/me') return { username: 'test', permissions }
    if (path === '/rooms/time') return { date: '2026-12-07', hour: 9, maxHours: 4, fixed: true, now: '2026-12-07T01:00:00Z' }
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

it('limits both selectors to future hours, closed weekdays and closing time', async () => {
  const app = await openWorkbench('ROOM_APPLY')
  const date = app.get('input[type=date]')
  await date.setValue('2026-12-07')
  const [start, end] = app.findAll('.form-grid select')
  expect(start.findAll('option').map(o => o.text())).toEqual(
    Array.from({length: 12}, (_, i) => (i + 10) + ':00'))
  await start.setValue('21')
  expect(end.findAll('option').map(o => o.text())).toEqual(['22:00'])
  expect(app.text()).toContain('08:00–22:00')
  await date.setValue('2026-12-06')
  expect(start.attributes('disabled')).toBeDefined()
  expect(end.attributes('disabled')).toBeDefined()
  expect(app.get('form .primary').attributes('disabled')).toBeDefined()
})

it('honours each room’s own weekdays and hours including midnight closing', async () => {
  const { openingHours, followingOpenDate } = await import('../src/components/application')
  const room = {...rooms[0], weekdays: [2], openHour: 20, closeHour: 24}
  const instant = Date.parse('2026-12-08T21:40:00+08:00')
  expect(openingHours(room, '2026-12-07', instant)).toEqual([])
  expect(openingHours(room, '2026-12-08', instant)).toEqual([22,23])
  expect(openingHours(room, '2026-12-08', instant + 2 * 3600000)).toEqual([])
  expect(openingHours(room, '2026-12-09', instant)).toEqual([])
  expect(followingOpenDate(room, '2026-12-08')).toBe('2026-12-15')
})

it('merges only personal room requests with seat reservations and separates filters', async () => {
  const app = await openWorkbench('SEAT_BOOK', 'ROOM_APPLY', 'DEPT_APPROVE')
  const common = { date: '2026-12-08', startHour: 10, endHour: 11, roomName: '阅览室' }
  const application = {...common, id:'room', applicant:'test', purpose:'小组汇报', status:'DEPT_PENDING', steps:[]}
  vi.mocked(request).mockImplementation(async path => {
    if (path === '/room-applications?mine=true') return [application, {...application, applicant: 'other', purpose: '审批队列'}]
    if (path === '/reservations') return [{...common, id:'seat', seatId:'s', seatLabel:'A1', status:'MISSED'}]
    if (path === '/rooms/time') return {now:'2026-12-07T01:00:00Z', fixed:true}
    return []
  })
  await app.findAll('.tabs button')[1].trigger('click')
  await flushPromises()
  expect(app.findAll('.record-card')).toHaveLength(2)
  expect(app.text()).toContain('待院系初审')
  expect(app.text()).not.toContain('审批队列')
  await app.get('.toolbar select').setValue('rooms')
  expect(app.text()).toContain('小组汇报')
  expect(app.text()).not.toContain('再次预约该座位')
  await app.get('.toolbar select').setValue('missed')
  expect(app.text()).toContain('未签到违约')
  expect(app.text()).not.toContain('小组汇报')
})

it('offers the current seat hour at 13:32 while room requests still start at 14:00', async () => {
  const now = '2026-12-07T05:32:00Z'
  vi.mocked(request).mockImplementation(async path => {
    if (path === '/me') return {username:'test', permissions:['SEAT_BOOK','ROOM_APPLY']}
    if (path === '/rooms/time') return {date:'2026-12-07',hour:13,minute:32,maxHours:4,fixed:true,now}
    if (path === '/rooms' || path === '/room-applications/rooms') return rooms
    return []
  })
  const app = mount(App, { global: { stubs: { RepairDesk: true } } })
  await flushPromises()
  expect(app.get('.filters select option').text()).toBe('13:00')
  expect(request).toHaveBeenCalledWith('/seats?date=2026-12-07&startHour=13&endHour=14')
  const date = app.get('.filters input[type=date]')
  await date.setValue('2026-12-08')
  await app.get('.filters select').setValue('9')
  await date.setValue('2026-12-07')
  expect((app.get('.filters select').element as HTMLSelectElement).value).toBe('13')
  await app.findAll('.reservation-modes button')[1].trigger('click')
  await flushPromises()
  await app.get('.form-grid input[type=date]').setValue('2026-12-07')
  expect(app.get('.form-grid select option').text()).toBe('14:00')
})

it('shows the actual sign-in cutoff and lets a student reuse a seat in the current hour', async () => {
  const app = await openWorkbench('SEAT_BOOK')
  const date = '2026-12-07'
  const booking = { date, id:'seat', seatId:'s', roomName:'阅览室', seatLabel:'A1',
    startHour:13, endHour:14, status:'RESERVED', checkInDeadline:'2026-12-07T05:47:00Z' }
  vi.mocked(request).mockImplementation(async path => {
    if (path === '/rooms/time') return {date,hour:13,minute:32,maxHours:4,fixed:true,now:'2026-12-07T05:32:00Z'}
    if (path === '/reservations') return [booking, {...booking,id:'old',seatId:'old-seat',seatLabel:'A2',
      startHour:9,endHour:10,status:'MISSED'}]
    return []
  })
  await app.findAll('.tabs button')[1].trigger('click')
  await flushPromises()
  expect(app.text()).toContain('请在 13:47:00 前签到')
  expect(app.findAll('.inline-form')).toHaveLength(1)
  await app.findAll('.record-action')[1].trigger('click')
  await app.get('.record-form input[type=date]').setValue(date)
  const hour = app.get('.record-form input[type=number]')
  expect(hour.attributes('min')).toBe('13')
  expect((hour.element as HTMLInputElement).value).toBe('13')
  await app.get('.record-form').trigger('submit')
  expect(post).toHaveBeenCalledWith('/reservations', {seatId:'old-seat',date,startHour:13,endHour:14})
})
