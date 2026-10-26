import test from 'node:test';
import assert from 'node:assert/strict';
import { createSeatQuery } from './seatQuery.js';

test('M1-FE-01: loading ends with an empty result', async () => {
  let resolve;
  const query = createSeatQuery(() => new Promise((done) => { resolve = done; }));
  const pending = query.search({ roomId: 'room-1' });
  assert.equal(query.state.loading, true);
  assert.equal(query.state.seats, null);
  resolve([]);
  await pending;
  assert.equal(query.state.loading, false);
  assert.deepEqual(query.state.seats, []);
  assert.equal(query.state.error, '');
});

test('M1-FE-01: failure retries the original snapshot and clears the error', async () => {
  const calls = [];
  const query = createSeatQuery(async (criteria) => {
    calls.push(criteria);
    if (calls.length === 1) throw new Error('网络不可用');
    return [{ seatId: 'seat-1', available: true }];
  });
  const criteria = { roomId: 'room-1' };
  await query.search(criteria);
  criteria.roomId = 'room-2';
  assert.equal(query.state.error, '网络不可用');
  assert.equal(query.state.loading, false);
  await query.retry();
  assert.deepEqual(calls, [{ roomId: 'room-1' }, { roomId: 'room-1' }]);
  assert.equal(query.state.error, '');
  assert.equal(query.state.seats[0].seatId, 'seat-1');
});

test('M1-FE-01: old responses cannot overwrite a newer query or reset', async () => {
  const pending = [];
  const query = createSeatQuery(() => new Promise((resolve) => pending.push(resolve)));
  const old = query.search({ roomId: 'old' });
  const latest = query.search({ roomId: 'new' });
  pending[1]([{ seatId: 'new' }]);
  await latest;
  pending[0]([{ seatId: 'old' }]);
  await old;
  assert.equal(query.state.seats[0].seatId, 'new');
  const cancelled = query.search({ roomId: 'cancelled' });
  query.reset();
  pending[2]([{ seatId: 'cancelled' }]);
  await cancelled;
  assert.equal(query.state.seats, null);
  assert.equal(query.state.loading, false);
});
