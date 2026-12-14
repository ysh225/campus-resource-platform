// @vitest-environment happy-dom

import { flushPromises, mount, type VueWrapper } from '@vue/test-utils'
import { defineComponent, h, nextTick } from 'vue'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import RepairDesk from '../src/components/RepairDesk.vue'
import type { RepairTicket } from '../src/components/repair'
import { ApiError, request, type User } from '../src/api'

vi.mock('../src/api', async importOriginal => {
  const actual = await importOriginal<typeof import('../src/api')>()
  return {
    ...actual,
    request: vi.fn(),
  }
})

const requestMock = vi.mocked(request)

const user: User = {
  username: 'student1',
  displayName: 'Student One',
  department: 'Computer Science',
  role: 'STUDENT',
  permissions: [],
}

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

const RepairCardStub = defineComponent({
  name: 'RepairCard',
  props: {
    ticket: { type: Object as () => RepairTicket, required: true },
    syncNotice: { type: String, default: '' },
  },
  emits: ['updated', 'reload'],
  setup(props) {
    return () => h('article', {
      class: 'repair-card-stub',
      'data-ticket-id': props.ticket.id,
      'data-status': props.ticket.status,
      'data-pending': props.ticket.pendingAction ?? '',
      'data-sync-notice': props.syncNotice,
    }, props.ticket.reference)
  },
})

let wrapper: VueWrapper | undefined
let visibility: DocumentVisibilityState

function deferred<T>() {
  let resolve!: (value: T) => void
  let reject!: (reason?: unknown) => void
  const promise = new Promise<T>((resolvePromise, rejectPromise) => {
    resolve = resolvePromise
    reject = rejectPromise
  })
  return { promise, resolve, reject }
}

async function settle() {
  await flushPromises()
  await nextTick()
}

async function advance(ms: number) {
  await vi.advanceTimersByTimeAsync(ms)
  await settle()
}

function mountDesk() {
  wrapper = mount(RepairDesk, {
    props: { user },
    global: {
      stubs: {
        RepairCard: RepairCardStub,
        RoomPicker: true,
      },
    },
  })
  return wrapper
}

function card(w: VueWrapper) {
  return w.findComponent(RepairCardStub)
}

function refreshButton(w: VueWrapper) {
  const button = w.findAll('button').find(node => node.text() === '刷新工单')
  if (!button) throw new Error('Refresh button not found')
  return button
}

beforeEach(() => {
  vi.useFakeTimers()
  requestMock.mockReset()
  visibility = 'visible'
  Object.defineProperty(document, 'visibilityState', {
    configurable: true,
    get: () => visibility,
  })
})

afterEach(() => {
  wrapper?.unmount()
  wrapper = undefined
  vi.clearAllTimers()
  vi.useRealTimers()
})

describe('RepairDesk pending polling', () => {
  it('T-01 does not poll when no ticket has a pending action', async () => {
    requestMock.mockResolvedValue([repair()])

    const w = mountDesk()
    await settle()
    await advance(300_000)

    expect(requestMock).toHaveBeenCalledTimes(1)
    expect(card(w).props('ticket').pendingAction).toBeNull()
  })

  it('T-02 polls a pending ticket even when the current filter hides it', async () => {
    const pending = repair({ pendingAction: 'START', status: 'ASSIGNED' })
    requestMock.mockResolvedValue([pending])

    const w = mountDesk()
    await settle()
    await w.find('select').setValue('CLOSED')
    expect(w.findAllComponents(RepairCardStub)).toHaveLength(0)

    await advance(3_000)

    expect(requestMock).toHaveBeenCalledTimes(2)
  })

  it('T-03 follows the approved 3, 5, 10, 20, 30 second backoff', async () => {
    requestMock.mockResolvedValue([repair({ pendingAction: 'START' })])

    mountDesk()
    await settle()

    await advance(2_999)
    expect(requestMock).toHaveBeenCalledTimes(1)
    await advance(1)
    expect(requestMock).toHaveBeenCalledTimes(2)

    await advance(4_999)
    expect(requestMock).toHaveBeenCalledTimes(2)
    await advance(1)
    expect(requestMock).toHaveBeenCalledTimes(3)

    await advance(9_999)
    expect(requestMock).toHaveBeenCalledTimes(3)
    await advance(1)
    expect(requestMock).toHaveBeenCalledTimes(4)

    await advance(19_999)
    expect(requestMock).toHaveBeenCalledTimes(4)
    await advance(1)
    expect(requestMock).toHaveBeenCalledTimes(5)

    await advance(29_999)
    expect(requestMock).toHaveBeenCalledTimes(5)
    await advance(1)
    expect(requestMock).toHaveBeenCalledTimes(6)
    await advance(30_000)
    expect(requestMock).toHaveBeenCalledTimes(7)
  })

  it('T-04 never starts a second GET while the first GET is unresolved', async () => {
    const second = deferred<RepairTicket[]>()
    const pending = repair({ pendingAction: 'START' })
    requestMock
      .mockResolvedValueOnce([pending])
      .mockReturnValueOnce(second.promise)

    mountDesk()
    await settle()
    await advance(3_000)
    expect(requestMock).toHaveBeenCalledTimes(2)

    await advance(60_000)
    expect(requestMock).toHaveBeenCalledTimes(2)

    second.resolve([pending])
    await settle()
  })

  it('T-05 joins a manual refresh to an automatic GET already in flight', async () => {
    const second = deferred<RepairTicket[]>()
    const pending = repair({ pendingAction: 'START' })
    requestMock
      .mockResolvedValueOnce([pending])
      .mockReturnValueOnce(second.promise)

    const w = mountDesk()
    await settle()
    await advance(3_000)
    await refreshButton(w).trigger('click')
    await settle()

    expect(requestMock).toHaveBeenCalledTimes(2)

    second.resolve([pending])
    await settle()
  })

  it('T-06 pauses while hidden and checks immediately when visible', async () => {
    requestMock.mockResolvedValue([repair({ pendingAction: 'START' })])

    mountDesk()
    await settle()

    visibility = 'hidden'
    document.dispatchEvent(new Event('visibilitychange'))
    await advance(60_000)
    expect(requestMock).toHaveBeenCalledTimes(1)

    visibility = 'visible'
    document.dispatchEvent(new Event('visibilitychange'))
    await settle()
    expect(requestMock).toHaveBeenCalledTimes(2)
  })

  it('T-07 removes timers, listeners and late writes after unmount', async () => {
    const second = deferred<RepairTicket[]>()
    requestMock
      .mockResolvedValueOnce([repair({ pendingAction: 'START' })])
      .mockReturnValueOnce(second.promise)

    const w = mountDesk()
    await settle()
    await advance(3_000)
    expect(requestMock).toHaveBeenCalledTimes(2)

    w.unmount()
    wrapper = undefined
    second.resolve([repair({ pendingAction: null, status: 'IN_PROGRESS' })])
    await settle()
    visibility = 'visible'
    document.dispatchEvent(new Event('visibilitychange'))
    await advance(300_000)

    expect(requestMock).toHaveBeenCalledTimes(2)
  })

  it('T-08 prevents an older GET response from overwriting a newer ticket update', async () => {
    const second = deferred<RepairTicket[]>()
    const pending = repair({ pendingAction: 'START' })
    requestMock
      .mockResolvedValueOnce([pending])
      .mockReturnValueOnce(second.promise)

    const w = mountDesk()
    await settle()
    await advance(3_000)

    const updated = repair({
      pendingAction: null,
      status: 'AWAITING_ACCEPTANCE',
      canStart: false,
      canAccept: true,
    })
    card(w).vm.$emit('updated', updated)
    await nextTick()

    second.resolve([repair({ pendingAction: 'START', status: 'ASSIGNED' })])
    await settle()

    expect(card(w).props('ticket').status).toBe('AWAITING_ACCEPTANCE')
  })

  it('T-09 pauses after five visible minutes and manual refresh opens a new window', async () => {
    requestMock.mockResolvedValue([repair({ pendingAction: 'START' })])

    const w = mountDesk()
    await settle()
    await advance(300_000)

    expect(w.text()).toContain('自动检查已暂停')
    expect(card(w).props('ticket').pendingAction).toBe('START')
    const pausedRequests = requestMock.mock.calls.length

    await refreshButton(w).trigger('click')
    await settle()
    expect(requestMock).toHaveBeenCalledTimes(pausedRequests + 1)
    expect(w.text()).not.toContain('自动检查已暂停')

    await advance(3_000)
    expect(requestMock).toHaveBeenCalledTimes(pausedRequests + 2)
  })

  it('T-11 preserves pending information and keeps backing off after a 503 check', async () => {
    const pending = repair({ pendingAction: 'START' })
    requestMock
      .mockResolvedValueOnce([pending])
      .mockRejectedValueOnce(new ApiError(503, 'temporary unavailable'))
      .mockResolvedValue([pending])

    const w = mountDesk()
    await settle()
    card(w).vm.$emit('reload', '操作已登记，正在等待服务同步。')
    await settle()

    expect(requestMock).toHaveBeenCalledTimes(2)
    expect(w.text()).toContain('操作已登记，正在等待服务同步。')
    expect(card(w).exists()).toBe(true)

    await advance(2_999)
    expect(requestMock).toHaveBeenCalledTimes(2)
    await advance(1)
    expect(requestMock).toHaveBeenCalledTimes(3)
    await advance(5_000)
    expect(requestMock).toHaveBeenCalledTimes(4)
    expect(card(w).props('ticket').pendingAction).toBe('START')
    expect(w.text()).toContain('操作已登记，正在等待服务同步。')
    expect(w.text()).not.toContain('temporary unavailable')
  })

  it('T-12 does not report success when pending disappears before the business state is reached', async () => {
    requestMock
      .mockResolvedValueOnce([repair({ pendingAction: 'START', status: 'ASSIGNED' })])
      .mockResolvedValue([repair({ pendingAction: null, status: 'ASSIGNED' })])

    const w = mountDesk()
    await settle()
    await advance(3_000)

    expect(card(w).props('ticket').status).toBe('ASSIGNED')
    expect(card(w).props('syncNotice')).toContain('暂时无法确认操作结果')
    expect(w.text()).not.toContain('操作已完成')
  })

  it('does not treat cleared ACCEPT pendingAction as CLOSED when status stays AWAITING_ACCEPTANCE', async () => {
    requestMock
      .mockResolvedValueOnce([
        repair({
          pendingAction: 'ACCEPT',
          status: 'AWAITING_ACCEPTANCE',
          canStart: false,
          canAccept: false,
        }),
      ])
      .mockResolvedValue([
        repair({
          pendingAction: null,
          status: 'AWAITING_ACCEPTANCE',
          canStart: false,
          canAccept: true,
        }),
      ])

    const w = mountDesk()
    await settle()
    await advance(3_000)

    expect(card(w).props('ticket').status).toBe('AWAITING_ACCEPTANCE')
    expect(card(w).attributes('data-status')).toBe('AWAITING_ACCEPTANCE')
    expect(card(w).props('syncNotice')).toContain('暂时无法确认操作结果')
    expect(w.text()).not.toContain('操作已完成')
  })

  it.each([401, 403])('T-13 stops polling after a %s authorization failure', async status => {
    requestMock
      .mockResolvedValueOnce([repair({ pendingAction: 'START' })])
      .mockRejectedValueOnce(new ApiError(status, 'authorization failed'))

    mountDesk()
    await settle()
    await advance(3_000)
    expect(requestMock).toHaveBeenCalledTimes(2)

    await advance(600_000)
    expect(requestMock).toHaveBeenCalledTimes(2)
  })

  it('T-14 does not infer success when the pending ticket is missing from a list response', async () => {
    requestMock
      .mockResolvedValueOnce([repair({ pendingAction: 'START', status: 'ASSIGNED' })])
      .mockResolvedValueOnce([])
      .mockResolvedValue([repair({ pendingAction: 'START', status: 'ASSIGNED' })])

    const w = mountDesk()
    await settle()
    await advance(3_000)

    expect(card(w).exists()).toBe(true)
    expect(card(w).props('ticket').pendingAction).toBe('START')
    expect(card(w).props('syncNotice')).toContain('未返回')

    await advance(5_000)
    expect(requestMock).toHaveBeenCalledTimes(3)
  })

  it('stops automatic checks after START reaches IN_PROGRESS', async () => {
    requestMock
      .mockResolvedValueOnce([repair({ pendingAction: 'START', status: 'ASSIGNED' })])
      .mockResolvedValue([repair({
        pendingAction: null,
        status: 'IN_PROGRESS',
        canStart: false,
        canComplete: true,
      })])

    const w = mountDesk()
    await settle()
    await advance(3_000)
    expect(card(w).props('ticket').status).toBe('IN_PROGRESS')

    await advance(300_000)
    expect(requestMock).toHaveBeenCalledTimes(2)
  })

  it('stops automatic checks after ACCEPT reaches CLOSED', async () => {
    requestMock
      .mockResolvedValueOnce([repair({ pendingAction: 'ACCEPT', status: 'AWAITING_ACCEPTANCE', canStart: false, canAccept: false })])
      .mockResolvedValue([repair({
        pendingAction: null,
        status: 'CLOSED',
        canStart: false,
        canAccept: false,
        rating: 5,
      })])

    const w = mountDesk()
    await settle()
    await advance(3_000)
    expect(card(w).props('ticket').status).toBe('CLOSED')

    await advance(300_000)
    expect(requestMock).toHaveBeenCalledTimes(2)
  })

  it('stops automatic checks when a command requires manual review', async () => {
    requestMock.mockResolvedValue([repair({
      pendingAction: 'START',
      status: 'ASSIGNED',
      canStart: false,
      command: {
        operation: 'START',
        status: 'NEEDS_REVIEW',
        errorCode: 'RETRY_EXHAUSTED',
        lastAttemptAt: '2026-12-12T00:00:10Z',
        nextRetryAt: null,
        retryable: false,
        needsReview: true,
        canRetry: true,
      },
    })])

    const w = mountDesk()
    await settle()
    await advance(300_000)

    expect(requestMock).toHaveBeenCalledTimes(1)
    expect(card(w).props('ticket').pendingAction).toBe('START')
    expect(card(w).props('ticket').command.status).toBe('NEEDS_REVIEW')
  })

  it('polls an independent retryable notification without marking core work pending', async () => {
    requestMock.mockResolvedValue([repair({
      pendingAction: null,
      status: 'CLOSED',
      canStart: false,
      canComplete: false,
      canAccept: false,
      notificationCommand: {
        operation: 'NOTIFY',
        status: 'RETRYABLE',
        errorCode: 'M1_UNAVAILABLE',
        lastAttemptAt: '2026-12-12T00:00:10Z',
        nextRetryAt: '2026-12-12T00:00:20Z',
        retryable: true,
        needsReview: false,
        canRetry: false,
      },
    })])

    const w = mountDesk()
    await settle()
    expect(card(w).props('ticket').pendingAction).toBeNull()

    await advance(3_000)

    expect(requestMock).toHaveBeenCalledTimes(2)
  })
})
