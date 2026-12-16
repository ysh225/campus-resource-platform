// @vitest-environment happy-dom

import { enableAutoUnmount, flushPromises, mount } from '@vue/test-utils'
import { afterEach, expect, it, vi } from 'vitest'
import CatalogManager from '../src/components/CatalogManager.vue'
import { request } from '../src/api'

vi.mock('../src/api', async importOriginal => ({
  ...await importOriginal<typeof import('../src/api')>(),
  request: vi.fn(),
}))
enableAutoUnmount(afterEach)
afterEach(() => { vi.unstubAllGlobals(); vi.resetAllMocks() })
const rooms = [1,2,3,4].map(n => ({
  id: 'r' + n, name: '教室' + n, building: n === 4 ? 'B' : 'A', floor: 2, roomNumber: String(n),
  openHour: 8, closeHour: 22, weekdays: [1,2,3,4,5], enabled: true, retired: false
}))

it('preserves a seat draft and filter if navigation is cancelled', async () => {
  vi.mocked(request).mockImplementation(async path => path === '/manage/rooms' ? rooms : [])
  const confirm = vi.fn().mockReturnValue(false)
  vi.stubGlobal('confirm', confirm)
  const page = mount(CatalogManager)
  await flushPromises()
  const button = (label: string) => page.findAll('button').find(b => b.text() === label)!
  await button('登记座位').trigger('click')
  await page.get('form input').setValue('南窗')
  await page.findAll('[aria-pressed]')[1].trigger('click')
  await button('下一页').trigger('click')
  await page.get('section select').setValue('B')
  expect((page.get('section select').element as HTMLSelectElement).value).toBe('')
  expect((page.get('form input').element as HTMLInputElement).value).toBe('南窗')
  expect(page.vm.canLeave()).toBe(false)
  expect(confirm).toHaveBeenCalledTimes(4)
  confirm.mockReturnValue(true)
  await page.findAll('[aria-pressed]')[1].trigger('click')
  expect(page.find('form').exists()).toBe(false)
  expect(page.get('.room-address').text()).toContain('教室2')
})

it('never flashes empty seats or displays a stale request after switching rooms', async () => {
  let finish!: (value: unknown) => void
  vi.mocked(request).mockImplementation(async path => {
    if (path === '/manage/rooms') return rooms
    if (path.endsWith('/r1/seats')) return new Promise(resolve => { finish = resolve })
    return [{id:'other', label:'北窗座位', outlet:'NONE', enabled:true}]
  })
  const page = mount(CatalogManager)
  await flushPromises()
  expect(page.text()).toContain('正在读取座位')
  expect(page.text()).not.toContain('暂无座位')
  await page.findAll('[aria-pressed]')[1].trigger('click')
  await flushPromises()
  finish([])
  await flushPromises()
  expect(page.text()).toContain('北窗座位')
  expect(page.text()).not.toContain('暂无座位')
})
