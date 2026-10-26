import test from 'node:test';
import assert from 'node:assert/strict';
import { createReservation } from './reservation.js';

const slot = { startTime: '2099-01-01T09:00:00+08:00', endTime: '2099-01-01T10:00:00+08:00' };
const seat = { seatId: 'opaque-seat-id', seatNo: 'A01', available: true };

test('M1-FE-02: unavailable and unknown seats cannot be selected', () => {
  const booking = createReservation(() => {});
  booking.select({ ...seat, available: false }, slot);
  assert.equal(booking.state.selected, null);
  booking.select({ ...seat, available: undefined }, slot);
  assert.equal(booking.state.selected, null);
  booking.select(seat, slot);
  assert.equal(booking.state.selected.seatId, seat.seatId);
});

test('M1-FE-02: submits unique seat ID and time snapshot only once while pending', async () => {
  const calls = [];
  let resolve;
  const booking = createReservation((payload) => {
    calls.push(payload);
    return new Promise((done) => { resolve = done; });
  });
  const original = { ...seat };
  booking.select(original, slot);
  original.seatId = 'changed';
  const first = booking.submit();
  await booking.submit();
  booking.clear();
  assert.equal(booking.state.pending, true);
  assert.deepEqual(calls, [{ seatId: seat.seatId, ...slot }]);
  resolve({ id: 'reservation-1', status: 'RESERVED' });
  await first;
  assert.equal(booking.state.result.id, 'reservation-1');
  assert.equal(booking.state.selected, null);
  assert.equal(booking.state.pending, false);
});

test('M1-FE-02: uncertain result blocks duplicate creation and never shows success', async () => {
  let calls = 0;
  const booking = createReservation(async () => { calls++; throw new Error('connection lost'); });
  booking.select(seat, slot);
  await booking.submit();
  await booking.submit();
  assert.equal(calls, 1);
  assert.equal(booking.state.uncertain, true);
  assert.equal(booking.state.result, null);
  assert.match(booking.state.error, /待确认/);
});

test('M1-FE-02: definite rejection clears selection without claiming success', async () => {
  const booking = createReservation(async () => {
    throw Object.assign(new Error('座位已被占用'), { definitive: true });
  });
  booking.select(seat, slot);
  await booking.submit();
  assert.equal(booking.state.selected, null);
  assert.equal(booking.state.result, null);
  assert.equal(booking.state.uncertain, false);
  assert.equal(booking.state.error, '座位已被占用');
});
