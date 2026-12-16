// @vitest-environment happy-dom

import { flushPromises, mount } from '@vue/test-utils'
import { defineComponent, h } from 'vue'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import RepairCard from '../src/components/RepairCard.vue'
import type { RepairCommand, RepairTicket } from '../src/components/repair'
import { ApiError, post } from '../src/api'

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

function repairCommand(overrides: Partial<RepairCommand> = {}): RepairCommand {
  return {
    operation: 'START',
    status: 'PENDING',
    errorCode: null,
    lastAttemptAt: '2026-12-12T00:00:10Z',
    nextRetryAt: null,
    retryable: true,
    needsReview: false,
    canRetry: false,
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
  it('requires a dispatcher inspection note without asking for a reporter score', async () => {
    wrapper = mount(RepairCard, { props: { ticket: repair({
      status: 'AWAITING_ACCEPTANCE', canStart: false, canAccept: true, dispatchAcceptance: true,
      acceptanceOverdue: true, deadline: '2030-02-06T03:00:00Z',
      steps: [{ action: 'COMPLETED', actor: 'tech1', at: '2030-02-05T03:00:00Z', note: '更换灯管' }],
    }) } })
    expect(wrapper.text()).toContain('验收截止')
    expect(wrapper.text()).toContain('验收已超时')
    expect(wrapper.text()).toContain('更换灯管')
    await wrapper.get('.record-action').trigger('click')
    expect(wrapper.find('select').exists()).toBe(false)
    expect(wrapper.get('button.primary').attributes('disabled')).toBeDefined()
    await wrapper.get('textarea').setValue('  现场通过  ')
    postMock.mockResolvedValueOnce(repair({ status: 'CLOSED' }))
    await wrapper.get('form').trigger('submit')
    expect(postMock).toHaveBeenCalledWith('/repairs/ticket-1/accept', { note: '现场通过' })
  })

  it('lets the reporter add a score to a closed ticket without accepting it again', async () => {
    wrapper = mount(RepairCard, { props: { ticket: repair({ status: 'CLOSED', canStart: false, canRate: true }) } })
    expect(wrapper.get('.record-action').text()).toBe('补充评价')
    await wrapper.get('.record-action').trigger('click')
    expect(wrapper.get('button.primary').attributes('disabled')).toBeDefined()
    await wrapper.get('select').setValue('4')
    postMock.mockResolvedValueOnce(repair({ status: 'CLOSED', rating: 4 }))
    await wrapper.get('form').trigger('submit')
    expect(postMock).toHaveBeenCalledWith('/repairs/ticket-1/rate', { rating: 4, note: '' })
  })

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

  it('emits reload with backend pending message on 503 start without reporting success', async () => {
    postMock.mockRejectedValueOnce(
      new ApiError(503, '操作已登记，正在同步座位状态；系统会自动重试，请稍后刷新。'),
    )
    wrapper = mount(RepairCard, {
      props: { ticket: repair() },
      attachTo: document.body,
    })

    await wrapper.findAll('button').find(button => button.text() === '开始维修')!.trigger('click')
    await wrapper.findAll('button').find(button => button.text() === '确认开工')!.trigger('click')
    await flushPromises()

    expect(postMock).toHaveBeenCalledTimes(1)
    expect(wrapper.emitted('reload')).toEqual([
      ['操作已登记，正在同步座位状态；系统会自动重试，请稍后刷新。'],
    ])
    expect(wrapper.emitted('updated')).toBeUndefined()
    expect(wrapper.text()).not.toContain('操作已完成')
  })
})

describe('RepairCard BX reference', () => {
  it('shows the BX reference without expanding processing history', () => {
    wrapper = mount(RepairCard, {
      props: { ticket: repair({ reference: 'BX-000031' }) },
    })

    expect(wrapper.get('.ticket-reference').text()).toContain('BX 单号')
    expect(wrapper.get('.ticket-reference').text()).toContain('BX-000031')
    expect(wrapper.get('details').attributes('open')).toBeUndefined()
  })

  it('distinguishes two tickets in the same room by BX reference', () => {
    const Cards = defineComponent({
      setup() {
        return () => h('div', [
          h(RepairCard, { ticket: repair({ id: 'ticket-a', reference: 'BX-000041' }) }),
          h(RepairCard, { ticket: repair({ id: 'ticket-b', reference: 'BX-000042' }) }),
        ])
      },
    })
    wrapper = mount(Cards)

    const references = wrapper.findAll('.ticket-reference').map(node => node.text())
    expect(references).toHaveLength(2)
    expect(references[0]).toContain('BX-000041')
    expect(references[1]).toContain('BX-000042')
    expect(wrapper.text().match(/Engineering Building 101/g)).toHaveLength(2)
  })

  it('keeps the BX reference visible while synchronization is pending', () => {
    wrapper = mount(RepairCard, {
      props: {
        ticket: repair({
          reference: 'BX-000051',
          pendingAction: 'START',
          status: 'ASSIGNED',
          canStart: false,
        }),
      },
    })

    expect(wrapper.get('.ticket-reference').text()).toContain('BX-000051')
    expect(wrapper.text()).toContain('正在同步开工')
  })

  it('keeps the BX reference visible for a closed historical ticket', () => {
    wrapper = mount(RepairCard, {
      props: {
        ticket: repair({
          reference: 'BX-000061',
          status: 'CLOSED',
          rating: 5,
          evaluation: 'Repair verified',
          canStart: false,
        }),
      },
    })

    expect(wrapper.get('.ticket-reference').text()).toContain('BX-000061')
    expect(wrapper.text()).toContain('已关闭')
    expect(wrapper.text()).toContain('5 / 5')
  })

  it('shows a clear fallback when the backend reference is missing', () => {
    wrapper = mount(RepairCard, {
      props: {
        ticket: repair({ reference: undefined as unknown as string }),
      },
    })

    expect(wrapper.get('.ticket-reference').text()).toContain('BX 单号')
    expect(wrapper.get('.ticket-reference').text()).toContain('待补充')
  })
})

describe('RepairCard command lifecycle', () => {
  it('distinguishes automatic retry and an unconfirmed result', () => {
    wrapper = mount(RepairCard, {
      props: {
        ticket: repair({
          pendingAction: 'START',
          canStart: false,
          command: repairCommand({
            status: 'RETRYABLE',
            errorCode: 'DEPENDENCY_HTTP_503',
            nextRetryAt: '2026-12-12T00:00:20Z',
          }),
        }),
      },
    })

    expect(wrapper.text()).toContain('暂时故障')
    expect(wrapper.text()).toContain('系统将自动重试')
    expect(wrapper.text()).toContain('下次核验时间')

    wrapper.setProps({
      ticket: repair({
        pendingAction: 'START',
        canStart: false,
        command: repairCommand({ status: 'UNCERTAIN' }),
      }),
    })
    return wrapper.vm.$nextTick().then(() => {
      expect(wrapper!.text()).toContain('结果未确认')
      expect(wrapper!.text()).toContain('业务操作仍保持限制')
    })
  })

  it('shows explicit rejection without reporting success', () => {
    wrapper = mount(RepairCard, {
      props: {
        ticket: repair({
          pendingAction: null,
          status: 'ASSIGNED',
          canStart: true,
          command: repairCommand({
            status: 'REJECTED',
            errorCode: 'M1_STATE_CONFLICT',
            nextRetryAt: '2026-12-12T00:00:20Z',
            retryable: false,
          }),
        }),
      },
    })

    expect(wrapper.text()).toContain('操作被拒绝')
    expect(wrapper.text()).toContain('本次操作未成功')
    expect(wrapper.text()).not.toContain('操作已确认')
    expect(wrapper.text()).not.toContain('下次核验时间')
  })

  it('offers a safe recheck for NEEDS_REVIEW and reloads without claiming success', async () => {
    postMock.mockResolvedValueOnce(repairCommand({
      status: 'PENDING',
      needsReview: false,
      canRetry: false,
    }))
    wrapper = mount(RepairCard, {
      props: {
        ticket: repair({
          pendingAction: 'START',
          canStart: false,
          command: repairCommand({
            status: 'NEEDS_REVIEW',
            errorCode: 'RETRY_EXHAUSTED',
            retryable: false,
            needsReview: true,
            canRetry: true,
          }),
        }),
      },
    })

    expect(wrapper.text()).toContain('自动重试已暂停')
    await wrapper.findAll('button').find(button => button.text() === '重新核验操作')!.trigger('click')
    await flushPromises()

    expect(postMock).toHaveBeenCalledWith('/repairs/ticket-1/commands/START/review', {})
    expect(wrapper.emitted('reload')?.[0]?.[0]).toContain('服务端确认真实业务状态前')
    expect(wrapper.text()).not.toContain('操作已确认')
  })

  it('does not expose a fake recheck button or next retry time for an unauthorized viewer', () => {
    wrapper = mount(RepairCard, {
      props: {
        ticket: repair({
          pendingAction: 'START',
          canStart: false,
          command: repairCommand({
            status: 'NEEDS_REVIEW',
            nextRetryAt: '2026-12-12T00:00:20Z',
            retryable: false,
            needsReview: true,
            canRetry: false,
          }),
        }),
      },
    })

    expect(wrapper.text()).toContain('需要重新核验')
    expect(wrapper.findAll('button').some(button => button.text() === '重新核验操作')).toBe(false)
    expect(wrapper.text()).not.toContain('下次核验时间')
  })

  it('shows an independent NOTIFY review for a dispatcher without hiding core actions', async () => {
    postMock.mockResolvedValueOnce(repairCommand({
      operation: 'NOTIFY',
      status: 'PENDING',
      retryable: true,
      canRetry: false,
    }))
    wrapper = mount(RepairCard, {
      props: {
        ticket: repair({
          status: 'IN_PROGRESS',
          canStart: false,
          canComplete: true,
          canAccept: false,
          command: repairCommand({
            operation: 'START',
            status: 'SUCCEEDED',
            retryable: false,
            canRetry: false,
          }),
          notificationCommand: repairCommand({
            operation: 'NOTIFY',
            status: 'NEEDS_REVIEW',
            errorCode: 'M2_APPLICATION_MISSING',
            nextRetryAt: '2026-12-12T00:00:20Z',
            retryable: false,
            needsReview: true,
            canRetry: true,
          }),
        }),
      },
    })

    expect(wrapper.text()).toContain('通知自动重试已暂停')
    expect(wrapper.text()).not.toContain('下次核验时间')
    expect(wrapper.findAll('button').some(button => button.text() === '登记完工')).toBe(true)
    await wrapper.findAll('button').find(button => button.text() === '重新核验通知')!.trigger('click')
    await flushPromises()

    expect(postMock).toHaveBeenCalledWith('/repairs/ticket-1/commands/NOTIFY/review', {})
    expect(wrapper.emitted('reload')?.[0]?.[0]).toContain('服务端确认真实业务状态前')
  })
})
