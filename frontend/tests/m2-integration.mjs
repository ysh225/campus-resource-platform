// Opt-in: creates ONE real development application in the supplied LOCAL M2 test service.
// Never point this at business data. Credentials are supplied through environment variables.
import assert from 'node:assert/strict';
import { mkdir } from 'node:fs/promises';
import { createServer } from 'vite';
import { addDays, beijingDate } from '../src/modules/m2/domain.js';
const target = process.env.M2_TEST_API_TARGET;
if (!target || !['127.0.0.1', 'localhost', '[::1]'].includes(new URL(target).hostname)) throw new Error('M2_TEST_API_TARGET must explicitly select a local disposable test service.');
const password = process.env.M2_TEST_PASSWORD;
if (!password) throw new Error('Set M2_TEST_PASSWORD for the opt-in development seed accounts.');
const { chromium } = await import(process.env.M2_PLAYWRIGHT_MODULE || 'playwright');
const vite = await createServer({ server: { host: '127.0.0.1', port: 5179, strictPort: true, proxy: { '/api/m2': target } } });
await vite.listen();
const browser = await chromium.launch({ channel: 'msedge', headless: true });
const context = await browser.newContext({ viewport: { width: 1440, height: 1080 }, timezoneId: 'America/Los_Angeles' });
const page = await context.newPage();
const errors = [], requests = [], posts = [];
page.on('pageerror', e => errors.push(e.message));
page.on('request', req => { if (req.url().includes('/api/')) requests.push(new URL(req.url()).pathname); });
const screenshots = process.env.M2_SCREENSHOTS;
if (screenshots) await mkdir(screenshots, { recursive: true });
async function shot(name) { if (screenshots) await page.screenshot({ path: `${screenshots}/${name}.png`, fullPage: true }); }
let createdReceipt, replayReceipt, replayed;
await page.route('**/api/m2/applications', async route => {
  const req = route.request();
  posts.push({ key: req.headers()['idempotency-key'], payload: req.postDataJSON() });
  // Actual backend persists the request. Only delivery of the first response is disrupted.
  const response = await route.fetch();
  assert.equal(response.status(), posts.length === 1 ? 201 : 200);
  const body = await response.json();
  assert.equal(body.code, 'OK');
  if (posts.length === 1) { createdReceipt = body.data; return route.abort('failed'); }
  replayReceipt = body.data; replayed = response.headers()['idempotency-replayed'];
  return route.fulfill({ response });
});
async function login(username) {
  await page.getByLabel('账号', { exact: true }).fill(username);
  await page.getByLabel('密码', { exact: true }).fill(password);
  await page.getByRole('button', { name: '登录并查询教室' }).click();
}
try {
  await page.goto('http://127.0.0.1:5179/m2');
  await login('m2-applicant'); await page.getByText('公共教室101', { exact: true }).waitFor();
  await shot('real-rooms');
  await page.locator('.m2-room-card').filter({ hasText: '公共教室101' }).getByRole('button').click();
  await page.getByLabel('使用日期', { exact: true }).fill(addDays(beijingDate(), 1));
  await page.getByLabel(/使用人数/).fill('10');
  await page.getByLabel('开始时间', { exact: true }).selectOption('09:00');
  await page.getByLabel('结束时间', { exact: true }).selectOption('11:00');
  await page.getByLabel('使用用途', { exact: true }).fill('[M2前端独立联调] 课程项目讨论');
  await page.getByRole('button', { name: '核对申请条件与审批流程' }).click();
  await page.getByText('请核对这次申请', { exact: true }).waitFor();
  await shot('real-application');
  await page.getByRole('button', { name: '确认提交申请', exact: true }).click();
  await page.getByText('上一笔申请的结果尚未确认', { exact: true }).waitFor();
  await page.reload();
  await page.getByRole('button', { name: '使用原申请重试并获取回执' }).click();
  await page.getByText('申请已提交', { exact: true }).waitFor();
  assert.equal(posts.length, 2); assert.deepEqual(posts[0], posts[1]);
  assert.equal(replayed, 'true'); assert.deepEqual(replayReceipt, createdReceipt);
  await page.getByText(createdReceipt.applicationId, { exact: true }).waitFor();
  assert.equal(createdReceipt.status, 'PENDING_APPROVAL'); assert.equal(createdReceipt.stages.length, 2);
  await shot('real-receipt');
  await page.getByRole('button', { name: '退出 M2' }).click();
  await login('m2-viewer'); await page.getByText('公共教室101', { exact: true }).waitFor();
  await page.locator('.m2-room-card').filter({ hasText: '公共教室101' }).getByRole('button').click();
  await page.getByText('当前账号没有申请权限，可查看教室与开放时间。', { exact: true }).waitFor();
  assert.equal(await page.getByLabel('使用用途', { exact: true }).count(), 0);
  await page.getByRole('button', { name: '退出 M2' }).click();
  await page.getByRole('heading', { name: 'M2 账号登录' }).waitFor();
  assert.equal(await page.evaluate(() => sessionStorage.getItem('m2Token') === null), true);
  assert.equal(requests.every(p => p.startsWith('/api/m2/')), true);
  assert.deepEqual(errors, []);
  console.log('PASS: REAL M2 browser integration — login, room detail, rules, preflight, policy preview, POST 201 persisted, lost response, refresh, same-key POST 200 replay, identical receipt, read-only user and logout. No platform/M1/M3 calls.');
} finally { await context.close(); await browser.close(); await vite.close(); }
