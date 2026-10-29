import { test } from 'node:test';
import assert from 'node:assert/strict';
import { reactive } from 'vue';
import { createSubmission } from '../src/modules/m2/submission.js';
import { M2ApiError } from '../src/modules/m2/api.js';
const payload = { roomId: 'r1', startTime: '2026-11-01T09:00:00+08:00', endTime: '2026-11-01T10:00:00+08:00', attendeeCount: 10, purpose: '课程讨论' };
const receipt = { applicationId: 'a1', applicantId: 'u1', room: { id: 'r1' }, stages: [], status: 'PENDING_APPROVAL' };
function memory() { const data = new Map(); return { getItem: k => data.get(k), setItem: (k, v) => data.set(k, v) }; }
function manager(storage, send, extra = {}) { return createSubmission({ storage, send, userId: 'u1', ...extra }); }

test('M2-FE-04: persisted original key and payload survive network loss and page reload', async () => {
  const storage = memory(); let firstKey;
  const first = manager(storage, async (body, key) => {
    const persisted = JSON.parse(storage.getItem('m2Submission:u1'));
    assert.equal(persisted.attempt.key, key); assert.equal(persisted.attempt.status, 'sending');
    firstKey = key; throw new M2ApiError('network');
  });
  await assert.rejects(first.submit(payload));
  assert.equal(first.unresolved(), true);
  const restored = manager(storage, async (body, key) => { assert.deepEqual(body, payload); assert.equal(key, firstKey); return receipt; });
  assert.deepEqual(await restored.submit(restored.state.attempt.payload), receipt);
  assert.equal(restored.unresolved(), false);
});
test('M2-FE-04: interrupted in-flight request reloads as unknown and cannot be replaced', async () => {
  const storage = memory(); let release;
  const first = manager(storage, () => new Promise(resolve => { release = resolve; }));
  const running = first.submit(payload);
  const restored = manager(storage, async () => receipt);
  assert.equal(restored.unresolved(), true);
  await assert.rejects(restored.submit({ ...payload, purpose: 'another' }), /上一笔/);
  assert.throws(() => restored.startNew(), /上一笔/);
  release(receipt); await running;
});
test('M2-FE-04: double click and already successful receipt never send a second POST', async () => {
  let count = 0, release;
  const state = manager(memory(), () => { count++; return new Promise(resolve => { release = resolve; }); });
  const running = state.submit(payload);
  assert.equal(await state.submit(payload), null);
  release(receipt); await running;
  assert.deepEqual(await state.submit(payload), receipt);
  assert.equal(count, 1);
});
test('M2-FE-04: explicit validation rejection permits edits with a new key', async () => {
  const keys = []; let count = 0;
  const state = manager(memory(), async (body, key) => { keys.push(key); if (!count++) throw new M2ApiError('超容量', 409, 'CAPACITY_EXCEEDED'); return receipt; });
  await assert.rejects(state.submit(payload)); assert.equal(state.unresolved(), false);
  await state.submit({ ...payload, attendeeCount: 5 });
  assert.notEqual(keys[0], keys[1]);
});
test('M2-FE-04: failed replay authorization never disproves an earlier uncertain success', async () => {
  const storage = memory();
  await assert.rejects(manager(storage, async () => { throw new M2ApiError('断线'); }).submit(payload));
  const retry = manager(storage, async () => { throw new M2ApiError('权限已撤销', 403, 'FORBIDDEN'); });
  await assert.rejects(retry.submit(payload)); assert.equal(retry.unresolved(), true);
});
test('M2-FE-04: reused-key conflict blocks a silent duplicate with a different key', async () => {
  const state = manager(memory(), async () => { throw new M2ApiError('重复键', 409, 'IDEMPOTENCY_KEY_REUSED'); });
  await assert.rejects(state.submit(payload)); assert.equal(state.unresolved(), true);
  assert.throws(() => state.startNew());
});
test('M2-FE-04: unavailable storage fails before writing to server', async () => {
  let count = 0;
  const storage = { getItem: () => null, setItem: () => { throw new Error('quota'); } };
  const state = manager(storage, async () => { count++; return receipt; });
  await assert.rejects(state.submit(payload), /未发送/); assert.equal(count, 0); assert.equal(state.state.attempt, null);
});
test('M2-FE-04: receipts and recovery data are isolated by authenticated user', async () => {
  const storage = memory(); await manager(storage, async () => receipt).submit(payload);
  const other = manager(storage, async () => receipt, { userId: 'u2' });
  assert.equal(other.state.receipt, null); assert.equal(other.state.attempt, null);
  assert.equal(manager(storage, async () => receipt).state.receipt.applicationId, 'a1');
});
test('M2-FE-04: malformed or wrong-user receipt stays uncertain', async () => {
  const state = manager(memory(), async () => ({ ...receipt, applicantId: 'u2' }));
  await assert.rejects(state.submit(payload), /回执不完整/); assert.equal(state.unresolved(), true); assert.equal(state.state.receipt, null);
});
test('M2-FE-04: reactive Vue payload is serialized and immutable during submission', async () => {
  const form = reactive({ ...payload }); let release, sent;
  const state = manager(memory(), body => { sent = body; return new Promise(resolve => { release = resolve; }); }, { reactive });
  const running = state.submit(form); form.purpose = 'changed';
  assert.equal(sent.purpose, payload.purpose); release(receipt); await running;
  assert.equal(state.state.receipt.status, 'PENDING_APPROVAL');
  state.startNew(); assert.equal(state.state.attempt, null); assert.equal(state.state.receipt.applicationId, 'a1');
});
test('M2-FE-04: corrupt saved recovery data fails closed instead of generating a new key', () => {
  const storage = memory(); storage.setItem('m2Submission:u1', '{broken');
  assert.throws(() => manager(storage, async () => receipt), /恢复信息/);
});
