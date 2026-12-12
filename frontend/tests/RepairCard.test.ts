// @vitest-environment happy-dom

import { flushPromises, mount } from '@vue/test-utils'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import RepairCard from '../src/components/RepairCard.vue'
import type { RepairTicket } from '../src/components/repair'
import { post } from '../src/api'

vi.mock('../src/api', async importOriginal => {
  const actual = await importOriginal<typeof import('../src/api')>()
  return {
    ...actual,
    post: vi.fn(),
  }
})

const postMock = vi.mocked(post)

function repair(overrides: Partial<RepairTicket> = {}): RepairTicket {
  return {
    id: 'ticket-1',
    reference: 'BX-20261212-0001',
    roomId: 'room-1',
    roomName: 'Engineering Building 101',
    building: 'Engineering Building',
    floor: 1,
    roomNumber: '101',
    reporter: 'student1',
    technician: 'tech1',
    description: 'Projector does not turn on',
    pendingAction: null,
    status: 'ASSIGNED',
    reportedAt: '2026-12-12T00:00:00Z',
    deadline: '2026-12-12T01:00:00Z',
    rating: null,
    evaluation: null,
    steps: [],
    canAssign: false,
    canStart: true,
    canComplete: false,
    canAccept: false,
    ...overrides,
  }
}

function deferred<T>() {
  let resolve!: (value: T) => void
  const promise = new Promise<T>(resolvePromise => {
    resolve = resolvePromise
  })
  return { promise, resolve }
}

let wrapper: ReturnType<typeof mount> | undefined

beforeEach(() => {
  postMock.mockReset()
})

afterEach(() => {
  wrapper?.unmount()
  wrapper = undefined
})

describe('RepairCard operation feedback', () => {
  it('T-10 shows accessible feedback and sends one POST during rapid start clicks', async () => {
    const response = deferred<RepairTicket>()
    postMock.mockReturnValueOnce(response.promise)
    wrapper = mount(RepairCard, {
      props: { ticket: repair() },
      attachTo: document.body,
    })

    await wrapper.findAll('button').find(button => button.text() === '开始维修')!.trigger('click')
    const submit = wrapper.findAll('button').find(button => button.text() === '确认开工')!

    await submit.trigger('click')
    await submit.trigger('click')

    expect(postMock).toHaveBeenCalledTimes(1)
    expect(wrapper.get('[role="status"]').text()).toContain('正在等待座位服务确认')
    expect(submit.attributes('disabled')).toBeDefined()

    response.resolve(repair({
      pendingAction: 'START',
      status: 'ASSIGNED',
      canStart: false,
    }))
    await flushPromises()
  })

  it('uses seat-service feedback for acceptance without reporting success', async () => {
    const response = deferred<RepairTicket>()
    postMock.mockReturnValueOnce(response.promise)
    wrapper = mount(RepairCard, {
      props: {
        ticket: repair({
          status: 'AWAITING_ACCEPTANCE',
          canStart: false,
          canAccept: true,
          reporter: 'student1',
        }),
      },
      attachTo: document.body,
    })

    await wrapper.findAll('button').find(button => button.text() === '验收通过')!.trigger('click')
    await wrapper.find('select').setValue('5')
    const submit = wrapper.findAll('button').find(button => button.text() === '确认验收')!
    await submit.trigger('click')

    expect(postMock).toHaveBeenCalledTimes(1)
    expect(wrapper.get('[role="status"]').text()).toContain('正在等待座位服务确认')
    expect(wrapper.text()).not.toContain('操作已完成')

    response.resolve(repair({
      pendingAction: 'ACCEPT',
      status: 'AWAITING_ACCEPTANCE',
      canStart: false,
      canAccept: false,
      rating: 5,
    }))
    await flushPromises()
  })
})
