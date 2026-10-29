export const weekdays = ['周一', '周二', '周三', '周四', '周五', '周六', '周日'];
export const statusLabels = { PENDING_APPROVAL: '待审批', APPROVED: '已批准', REJECTED: '已驳回', CANCELLED: '已撤销', EXPIRED: '已超时', PENDING: '待处理', WAITING: '等待前序审批', SKIPPED: '已跳过' };

export function beijingDate(now = Date.now()) {
  return new Date(Number(now) + 8 * 3600000).toISOString().slice(0, 10);
}
export function addDays(date, days) {
  return new Date(Date.parse(`${date}T00:00:00Z`) + days * 86400000).toISOString().slice(0, 10);
}
export function minuteLabel(minute) {
  return `${String(Math.floor(minute / 60)).padStart(2, '0')}:${String(minute % 60).padStart(2, '0')}`;
}
export function timeChoices(step, includeEnd = false) {
  if (!Number.isInteger(step) || step < 1 || 60 % step !== 0) return [];
  return Array.from({ length: 1440 / step + (includeEnd ? 1 : 0) }, (_, i) => minuteLabel(i * step));
}
export function formatTime(value) {
  if (!value) return '激活此环节后确定';
  const date = new Date(value);
  if (Number.isNaN(date.getTime())) return '时间格式异常';
  return new Intl.DateTimeFormat('zh-CN', { timeZone: 'Asia/Shanghai', year: 'numeric', month: '2-digit',
    day: '2-digit', hour: '2-digit', minute: '2-digit', hourCycle: 'h23' }).format(date);
}
export function openingSchedule(windows = []) {
  return weekdays.map((day, i) => ({ day, hours: windows.filter(w => w.dayOfWeek === i + 1)
    .sort((a, b) => a.startMinute - b.startMinute)
    .map(w => `${minuteLabel(w.startMinute)}–${minuteLabel(w.endMinute)}`).join(' / ') || '不开放' }));
}
export function canApplyToRoom(room, eligibility, user) {
  return !!(room?.enabled && eligibility?.eligibleToApply &&
    (room.accessScope === 'CAMPUS' || room.departmentId === user?.departmentId));
}

// Frontend hints only. Server preflight and submission always enforce authoritative rules.
export function buildApplication(form, room, rules, now = Date.now()) {
  if (!rules) throw new Error('申请规则尚未加载，请重试。');
  if (!room?.enabled) throw new Error('该教室已停用，不能提交申请。');
  if (!/^\d{4}-\d{2}-\d{2}$/.test(form.date) || !timeChoices(rules.timeStepMinutes).includes(form.start) ||
      !timeChoices(rules.timeStepMinutes, true).includes(form.end)) throw new Error('请选择有效日期及符合时间粒度的起止时间。');
  const startTime = `${form.date}T${form.start}:00+08:00`;
  if (beijingDate(Date.parse(startTime)) !== form.date) throw new Error('申请日期无效。');
  const endTime = form.end === '24:00' ? `${addDays(form.date, 1)}T00:00:00+08:00` : `${form.date}T${form.end}:00+08:00`;
  const start = Date.parse(startTime), end = Date.parse(endTime);
  if (end <= start) throw new Error('结束时间必须晚于开始时间；24:00 表示当天结束。');
  if (start <= now) throw new Error('开始时间必须晚于当前时间（北京时间）。');
  if (start - now < rules.minLeadMinutes * 60000) throw new Error(`至少提前 ${rules.minLeadMinutes} 分钟申请。`);
  if ((end - start) / 60000 > rules.maxDurationMinutes) throw new Error(`单次申请不能超过 ${rules.maxDurationMinutes} 分钟。`);
  if (form.date > addDays(beijingDate(now), rules.maxAdvanceDays)) throw new Error(`最多提前 ${rules.maxAdvanceDays} 天申请。`);
  const attendeeCount = Number(form.attendeeCount);
  if (!Number.isInteger(attendeeCount) || attendeeCount < 1 || attendeeCount > 10000) throw new Error('使用人数须为 1～10000 的整数。');
  if (attendeeCount > room.capacity) throw new Error(`使用人数不能超过教室容量 ${room.capacity} 人。`);
  const purpose = form.purpose.trim();
  if (!purpose || [...purpose].length > 1000) throw new Error('请填写 1～1000 字的使用用途。');
  return { roomId: room.id, startTime, endTime, attendeeCount, purpose };
}
