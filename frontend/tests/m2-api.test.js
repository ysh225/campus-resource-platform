import { test } from 'node:test';
import assert from 'node:assert/strict';
import { createServer } from 'node:http';
import { createM2Api } from '../src/modules/m2/api.js';

function memory() { const data = new Map([['token', 'platform'], ['m2Token', 'm2-session']]); return { getItem: k => data.get(k), setItem: (k, v) => data.set(k, v), removeItem: k => data.delete(k) }; }
async function harness(t, handler, options = {}) {
  const server = createServer(async (req, res) => {
    try { await handler(req, res); } catch (error) { res.writeHead(500); res.end(error.message); }
  });
  await new Promise(resolve => server.listen(0, '127.0.0.1', resolve));
  t.after(() => { server.closeAllConnections(); server.close(); });
  const storage = memory();
  const api = createM2Api({ storage, fetchImpl: (path, init) => fetch(`http://127.0.0.1:${server.address().port}${path}`, init), ...options });
  return { api, storage };
}
function json(res, status, body) { res.writeHead(status, { 'Content-Type': 'application/json' }); res.end(JSON.stringify(body)); }

test('M2-FE-01: actual HTTP transport uses only M2 token and unwraps envelope', async t => {
  const { api } = await harness(t, (req, res) => {
    assert.equal(req.url, '/api/m2/auth/me');
    assert.equal(req.headers.authorization, 'Bearer m2-session');
    json(res, 200, { code: 'OK', data: { userId: 'u1' } });
  });
  assert.deepEqual(await api.me(), { userId: 'u1' });
});
test('M2-FE-01: login sends no old token and failed login does not clear platform session', async t => {
  const { api, storage } = await harness(t, async (req, res) => {
    assert.equal(req.headers.authorization, undefined);
    let body = ''; for await (const chunk of req) body += chunk;
    assert.deepEqual(JSON.parse(body), { username: 'applicant', password: 'incorrect' });
    json(res, 401, { code: 'UNAUTHORIZED', message: '账号或密码错误' });
  });
  await assert.rejects(api.login({ username: 'applicant', password: 'incorrect' }), e => e.status === 401 && e.code === 'UNAUTHORIZED');
  assert.equal(storage.getItem('token'), 'platform');
  assert.equal(storage.getItem('m2Token'), 'm2-session');
});
test('M2-FE-01: even non-JSON 401 clears only matching M2 session', async t => {
  let invalidated = 0;
  const { api, storage } = await harness(t, (req, res) => { res.writeHead(401); res.end('unauthorized'); }, { onUnauthorized: () => invalidated++ });
  await assert.rejects(api.me(), e => e.status === 401);
  assert.equal(storage.getItem('m2Token'), undefined);
  assert.equal(storage.getItem('token'), 'platform');
  assert.equal(invalidated, 1);
});
test('M2-FE-01: delayed old 401 never clears a newer login', async t => {
  let release, started;
  const ready = new Promise(resolve => { started = resolve; });
  const { api, storage } = await harness(t, async (req, res) => {
    started(); await new Promise(resolve => { release = resolve; }); json(res, 401, { code: 'UNAUTHORIZED' });
  });
  const result = api.me(); const failure = assert.rejects(result);
  await ready; storage.setItem('m2Token', 'new-session'); release(); await failure;
  assert.equal(storage.getItem('m2Token'), 'new-session');
});
test('M2-FE-02: filters preserve page and encode exact building codes', async t => {
  const { api } = await harness(t, (req, res) => {
    const url = new URL(req.url, 'http://local');
    assert.equal(url.searchParams.get('buildingCode'), 'A&B');
    assert.equal(url.searchParams.get('page'), '2');
    assert.equal(url.searchParams.get('includeDisabled'), 'false');
    assert.equal(url.searchParams.has('minCapacity'), false);
    json(res, 200, { code: 'OK', data: { items: [], total: 0, page: 2, size: 6 } });
  });
  assert.equal((await api.rooms({ buildingCode: 'A&B', page: 2, size: 6, includeDisabled: false, minCapacity: '' })).total, 0);
});
test('M2-FE-04: POST transmits body and idempotency key without client identity', async t => {
  const body = { roomId: 'r1', startTime: '2026-11-01T09:00:00+08:00', endTime: '2026-11-01T10:00:00+08:00', attendeeCount: 10, purpose: '课程' };
  const { api } = await harness(t, async (req, res) => {
    assert.equal(req.method, 'POST'); assert.equal(req.headers['idempotency-key'], 'Key.Case-1');
    let raw = ''; for await (const chunk of req) raw += chunk;
    assert.deepEqual(JSON.parse(raw), body);
    json(res, 201, { code: 'OK', data: { applicationId: 'a1' } });
  });
  assert.equal((await api.submit(body, 'Key.Case-1')).applicationId, 'a1');
});
test('M2-FE-04: 409 retains business code; gateway and malformed success are uncertain', async t => {
  let mode = 409;
  const { api } = await harness(t, (req, res) => {
    if (mode === 409) json(res, 409, { code: 'CAPACITY_EXCEEDED', message: '人数超限' });
    else { res.writeHead(mode); res.end('<html>Gateway</html>'); }
  });
  await assert.rejects(api.submit({}, 'key'), e => e.code === 'CAPACITY_EXCEEDED' && e.uncertain === false);
  mode = 502; await assert.rejects(api.submit({}, 'key'), e => e.status === 502 && e.uncertain);
  mode = 200; await assert.rejects(api.submit({}, 'key'), e => e.code === 'INVALID_RESPONSE' && e.uncertain);
});
test('M2-FE-04: timeout is reported as unknown outcome', async t => {
  const { api } = await harness(t, () => {}, { timeoutMs: 30 });
  await assert.rejects(api.submit({}, 'key'), e => e.uncertain && /超时/.test(e.message));
});
