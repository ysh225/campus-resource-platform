import type { RoomLocation } from '../rooms'

export const statusLabels = {
  REPORTED: '待派单',
  ASSIGNED: '已派单',
  IN_PROGRESS: '维修中',
  AWAITING_ACCEPTANCE: '待验收',
  CLOSED: '已关闭',
} as const

export type RepairStatus = keyof typeof statusLabels

export type RepairCommandStatus =
  | 'PENDING'
  | 'RETRYABLE'
  | 'UNCERTAIN'
  | 'SUCCEEDED'
  | 'REJECTED'
  | 'NEEDS_REVIEW'

export type RepairCommand = {
  operation: 'START' | 'ACCEPT' | 'NOTIFY'
  status: RepairCommandStatus
  errorCode: string | null
  lastAttemptAt: string | null
  nextRetryAt: string | null
  retryable: boolean
  needsReview: boolean
  canRetry: boolean
}

export const stepLabels: Record<string, string> = {
  REPORTED: '提交报修',
  ASSIGNED: '派单',
  STARTED: '开始维修',
  COMPLETED: '提交完工',
  RETURNED: '退回返修',
  ACCEPTED: '验收通过',
  RESPONSE_ESCALATED: '响应超时已升级',
  RESOLUTION_ESCALATED: '维修超时已升级',
  COMMAND_REVIEWED: '命令人工核验',
  COMMAND_RETRIED: '命令重新发起',
}

export type RepairTicket = RoomLocation & {
  id: string
  reference: string
  roomId: string
  roomName: string
  reporter: string
  technician: string | null
  description: string
  pendingAction?: 'START' | 'ACCEPT' | null
  command?: RepairCommand | null
  notificationCommand?: RepairCommand | null
  status: RepairStatus
  reportedAt: string
  deadline: string | null
  rating: number | null
  evaluation: string | null
  steps: { action: string; actor: string; at: string; note: string | null }[]
  canAssign: boolean
  canStart: boolean
  canComplete: boolean
  canAccept: boolean
}
