import { test } from 'node:test';
import assert from 'node:assert/strict';
import { addDays, beijingDate, buildApplication, canApplyToRoom, formatTime, openingSchedule, timeChoices } from '../src/modules/m2/domain.js';

const now = Date.parse('2026-10-28T00:00:00Z');
const room = { id: 'room-1', enabled: true, capacity: 40, departmentId: 'dept-a', accessScope: 'CAMPUS' };
const rules = { timeStepMinutes: 30, minLeadMinutes: 60, maxDurationMinutes: 480, maxAdvanceDays: 30 };
const form = { date: '2026-10-29', start: '09:00', end: '11:00', attendeeCount: '10', purpose: '  课程讨论  ' };
const build = patch => buildApplication({ ...form, ...patch }, room, rules, now);

test('M2-FE-03: dates use Beijing calendar even when the host timezone differs', () => {
  assert.equal(beijingDate(Date.parse('2026-10-28T16:30:00Z')), '2026-10-29');
  assert.equal(addDays('2026-12-31', 1), '2027-01-01');
  assert.match(formatTime('2026-10-28T16:30:00Z'), /2026\/10\/29 00:30/);
  assert.deepEqual(build({}), { roomId: 'room-1', startTime: '2026-10-29T09:00:00+08:00', endTime: '2026-10-29T11:00:00+08:00', attendeeCount: 10, purpose: '课程讨论' });
});
test('M2-FE-03: midnight end stays within starting day, without trusting browser local timezone', () => {
  assert.equal(build({ start: '22:00', end: '24:00' }).endTime, '2026-10-30T00:00:00+08:00');
  assert.throws(() => build({ start: '22:00', end: '01:00' }), /结束时间/);
});
test('M2-FE-03: server-configured step and duration are respected', () => {
  assert.equal(timeChoices(15).length, 96);
  assert.equal(timeChoices(30, true).at(-1), '24:00');
  assert.deepEqual(timeChoices(7), []);
  assert.throws(() => build({ start: '09:15' }), /时间粒度/);
  assert.throws(() => build({ end: '18:00' }), /480/);
  assert.doesNotThrow(() => build({ end: '17:00' }));
});
test('M2-FE-03: time boundaries include lead time and last allowed date', () => {
  assert.throws(() => build({ date: '2026-10-28', start: '08:00' }), /晚于/);
  assert.throws(() => build({ date: '2026-10-28', start: '08:30' }), /提前/);
  assert.doesNotThrow(() => build({ date: '2026-10-28', start: '09:00' }));
  assert.doesNotThrow(() => build({ date: '2026-11-27' }));
  assert.throws(() => build({ date: '2026-11-28' }), /提前/);
  assert.throws(() => build({ date: '2026-02-30' }), /日期无效/);
});
test('M2-FE-03: rejects fractions, empty or over-capacity attendance and blank purpose', () => {
  for (const attendeeCount of ['', 0, -1, 2.5, 41, 'abc']) assert.throws(() => build({ attendeeCount }));
  assert.throws(() => build({ purpose: ' \n ' }), /用途/);
  assert.doesNotThrow(() => build({ purpose: '🌱'.repeat(1000) }));
  assert.throws(() => build({ purpose: '🌱'.repeat(1001) }), /1000/);
});
test('M2-FE-02: permissions distinguish reading approval scope from applying', () => {
  const own = { departmentId: 'dept-a' }, other = { departmentId: 'dept-b' }, eligible = { eligibleToApply: true };
  assert.equal(canApplyToRoom(room, eligible, other), true);
  assert.equal(canApplyToRoom({ ...room, accessScope: 'DEPARTMENT' }, eligible, other), false);
  assert.equal(canApplyToRoom({ ...room, accessScope: 'DEPARTMENT' }, eligible, own), true);
  assert.equal(canApplyToRoom({ ...room, enabled: false }, eligible, own), false);
  assert.equal(canApplyToRoom(room, { eligibleToApply: false, canApprove: true }, own), false);
  assert.equal(canApplyToRoom(room, null, own), false);
});
test('M2-FE-02: opening gaps and closed weekdays remain visible', () => {
  const schedule = openingSchedule([{ dayOfWeek: 1, startMinute: 840, endMinute: 1440 }, { dayOfWeek: 1, startMinute: 480, endMinute: 720 }]);
  assert.equal(schedule[0].hours, '08:00–12:00 / 14:00–24:00');
  assert.equal(schedule[6].hours, '不开放');
});
