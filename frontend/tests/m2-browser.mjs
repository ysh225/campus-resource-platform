// Optional browser acceptance. Uses the real Vue UI; API responses below are contract fixtures,
// not a substitute for backend/database integration. No dependency or lockfile changes needed.
// M2_PLAYWRIGHT_MODULE may point to an externally installed playwright/index.mjs.
import assert from 'node:assert/strict';
import { mkdir } from 'node:fs/promises';
import { createServer } from 'vite';
import { addDays, beijingDate } from '../src/modules/m2/domain.js';
const { chromium } = await import(process.env.M2_PLAYWRIGHT_MODULE || 'playwright');
const vite = await createServer({ server: { host: '127.0.0.1', port: 5178, strictPort: true } });
await vite.listen();
const browser = await chromium.launch({ channel: 'msedge', headless: true });
const context = await browser.newContext({ viewport: { width: 1440, height: 1050 }, timezoneId: 'America/Los_Angeles' });
const page = await context.newPage();
const errors = [];
page.on('pageerror', e => errors.push(e.message));
const screenshots = process.env.M2_SCREENSHOTS;
if (screenshots) await mkdir(screenshots, { recursive: true });
async function shot(name) { if (screenshots) await page.screenshot({ path: `${screenshots}/${name}.png`, fullPage: true }); }
const room = { id: 'm2-room-campus-101', name: '公共教室101', buildingCode: 'M2-BUILDING-A', buildingName: '教学楼A', roomNumber: '101', capacity: 40, departmentId: 'dept-software', accessScope: 'CAMPUS', enabled: true };
const windows = Array.from({ length: 7 }, (_, i) => ({ dayOfWeek: i + 1, startMinute: 480, endMinute: 1320 }));
const policy = { policyId: 'p1', version: 1, name: '软件学院两级审批示例', totalTimeoutMinutes: 1440, approvalCutoffMinutes: 30, steps: [{ stepNumber: 1, name: '院系初审', approverId: 'reviewer', approverName: '审批演示用户', timeoutMinutes: 720 }, { stepNumber: 2, name: '教室终审', approverId: 'final', approverName: '终审演示用户', timeoutMinutes: 720 }] };
const rules = { timeZone: 'Asia/Shanghai', timeStepMinutes: 30, minLeadMinutes: 60, maxDurationMinutes: 480, maxAdvanceDays: 30, checksOtherModules: false };
let role = 'applicant', submitMode = 'drop', posted = [], checked = [], lastReceipt, roomFailure = false, preflightFailure = false, expire = false;
const calls = [];
await page.route('**/api/m2/**', async route => {
  const req = route.request(), url = new URL(req.url()), path = url.pathname;
  calls.push(`${req.method()} ${path}`);
  const respond = (data, status = 200) => route.fulfill({ status, json: { code: 'OK', message: 'success', data } });
  if (path.endsWith('/auth/login')) {
    const body = req.postDataJSON();
    if (body.password === 'incorrect') return route.fulfill({ status: 401, json: { code: 'UNAUTHORIZED', message: '账号或密码错误', data: null } });
    role = body.username; return respond({ token: `fixture-${role}`, tokenType: 'Bearer' });
  }
  if (expire) return route.fulfill({ status: 401, json: { code: 'UNAUTHORIZED', message: '会话过期', data: null } });
  if (path.endsWith('/auth/me')) return respond({ userId: `u-${role}`, displayName: role === 'applicant' ? '申请演示用户' : '审批演示用户', departmentId: 'dept-software', permissions: [], username: role });
  if (path.endsWith('/auth/logout')) return respond(null);
  if (path.endsWith('/eligibility')) return respond({ eligibleToApply: role === 'applicant', canApprove: role === 'reviewer', approvalDepartmentIds: role === 'reviewer' ? ['dept-software'] : [] });
  if (path.endsWith('/application-options')) return respond(rules);
  if (path === '/api/m2/rooms') {
    if (roomFailure) return route.fulfill({ status: 503, body: '<html>Gateway unavailable</html>' });
    const building = url.searchParams.get('buildingCode');
    if (building === 'SLOW') await new Promise(resolve => setTimeout(resolve, 350));
    if (building === 'EMPTY') return respond({ items: [], total: 0, page: 1, size: 6 });
    const result = building === 'SLOW' ? { ...room, name: '过期查询结果' } : room;
    return respond({ items: [result, ...(url.searchParams.get('includeDisabled') === 'true' ? [{ ...room, id: 'disabled', name: '停用教室301', enabled: false }] : [])], total: 7, page: Number(url.searchParams.get('page')), size: 6 });
  }
  if (path.endsWith('/approval-flow')) return respond(policy);
  if (path.endsWith('/check-application')) {
    checked.push(req.postDataJSON());
    return respond({ eligible: !preflightFailure, violations: preflightFailure ? [{ code: 'OUTSIDE_OPENING_HOURS', message: '时段未完整落在教室开放时间内' }] : [], notChecked: ['M2_RESERVATION_CONFLICTS', 'M1_SEAT_RESERVATIONS', 'M3_REPAIRS'] });
  }
  if (path === '/api/m2/applications') {
    posted.push({ key: req.headers()['idempotency-key'], payload: req.postDataJSON() });
    const p = req.postDataJSON();
    lastReceipt ||= { ...p, applicationId: 'm2-app-browser-fixture', applicantId: 'u-applicant', applicantName: '申请演示用户', room, policy, stages: policy.steps.map((s, i) => ({ ...s, status: i ? 'WAITING' : 'PENDING', deadline: i ? null : new Date().toISOString() })), status: 'PENDING_APPROVAL', currentStep: 1, createdAt: new Date().toISOString(), approvalDeadline: p.startTime };
    if (submitMode === 'reject') return route.fulfill({ status: 409, json: { code: 'NO_APPROVAL_WINDOW', message: '提交时审批窗口已关闭', data: null } });
    if (submitMode === 'drop') return route.abort('failed');
    return respond(lastReceipt, posted.length > 1 ? 200 : 201);
  }
  if (path.startsWith('/api/m2/rooms/')) return respond({ room: path.endsWith('/disabled') ? { ...room, enabled: false, name: '停用教室301' } : room, openingWindows: windows });
  throw new Error(`Unexpected endpoint ${path}`);
});

async function visible(text) { await page.getByText(text, { exact: true }).waitFor(); }
async function login(username, password = 'test-only-password') {
  await page.getByLabel('账号', { exact: true }).fill(username);
  await page.getByLabel('密码', { exact: true }).fill(password);
  await page.getByRole('button', { name: '登录并查询教室' }).click();
}
async function fillForm() {
  await page.getByLabel('使用日期', { exact: true }).fill(addDays(beijingDate(), 1));
  await page.getByLabel(/使用人数/).fill('10');
  await page.getByLabel('开始时间', { exact: true }).selectOption('09:00');
  await page.getByLabel('结束时间', { exact: true }).selectOption('11:00');
  await page.getByLabel('使用用途', { exact: true }).fill('[前端契约测试] 课程讨论');
}
try {
  await page.goto('http://127.0.0.1:5178/m2');
  await page.evaluate(() => sessionStorage.setItem('token', 'platform-untouched'));
  await shot('01-login');
  await login('applicant', 'incorrect'); await visible('账号或密码错误');
  await login('applicant'); await visible('公共教室101');
  assert.equal(await page.evaluate(() => sessionStorage.getItem('token')), 'platform-untouched');
  await shot('02-rooms');
  await page.getByRole('button', { name: '下一页', exact: true }).click(); await visible('第 2 / 2 页');
  await page.getByLabel('楼栋编码').fill('SLOW'); await page.getByRole('button', { name: '查询教室', exact: true }).click();
  await page.getByLabel('楼栋编码').fill('EMPTY'); await page.getByRole('button', { name: '查询教室', exact: true }).click();
  await visible('没有符合条件的教室'); await page.waitForTimeout(450);
  assert.equal(await page.getByText('过期查询结果', { exact: true }).count(), 0);
  await page.getByRole('button', { name: '清空筛选' }).click(); await visible('公共教室101');
  roomFailure = true; await page.getByRole('button', { name: '查询教室', exact: true }).click();
  await page.getByRole('button', { name: '重试查询' }).waitFor(); roomFailure = false;
  await page.getByRole('button', { name: '重试查询' }).click(); await visible('公共教室101');
  await page.getByLabel('包含已停用教室').check(); await page.getByRole('button', { name: '查询教室', exact: true }).click();
  await page.locator('.m2-room-card').filter({ hasText: '停用教室301' }).getByRole('button').click();
  await visible('该教室已停用，当前无法申请。');
  assert.equal(await page.getByLabel('使用用途', { exact: true }).count(), 0);
  await page.getByRole('button', { name: '返回教室列表' }).click();
  await page.locator('.m2-room-card').filter({ hasText: '公共教室101' }).getByRole('button').click();
  await fillForm(); preflightFailure = true;
  await page.getByRole('button', { name: '核对申请条件与审批流程' }).click(); await visible('时段未完整落在教室开放时间内');
  assert.equal(await page.getByRole('button', { name: '确认提交申请', exact: true }).count(), 0);
  preflightFailure = false;
  await page.getByRole('button', { name: '核对申请条件与审批流程' }).click(); await visible('请核对这次申请');
  await page.getByLabel('使用用途', { exact: true }).fill('[前端契约测试] 修改后的讨论');
  assert.equal(await page.getByRole('button', { name: '确认提交申请', exact: true }).count(), 0);
  await page.getByRole('button', { name: '核对申请条件与审批流程' }).click(); await visible('请核对这次申请');
  await shot('03-application');
  assert.match(checked.at(-1).startTime, /T09:00:00\+08:00$/);
  submitMode = 'reject';
  await page.getByRole('button', { name: '确认提交申请', exact: true }).click();
  await visible('提交时审批窗口已关闭');
  assert.equal(await page.getByLabel('使用用途', { exact: true }).inputValue(), '[前端契约测试] 修改后的讨论');
  assert.equal(await page.getByLabel('使用用途', { exact: true }).isEnabled(), true);
  await page.getByLabel('使用用途', { exact: true }).fill('[前端契约测试] 重新安排的讨论');
  await page.getByRole('button', { name: '核对申请条件与审批流程' }).click(); await visible('请核对这次申请');
  submitMode = 'drop'; lastReceipt = null;
  await page.getByRole('button', { name: '确认提交申请', exact: true }).click();
  await visible('上一笔申请的结果尚未确认'); await page.reload();
  await visible('上一笔申请的结果尚未确认'); submitMode = 'success';
  await page.getByRole('button', { name: '使用原申请重试并获取回执' }).click();
  await visible('申请已提交'); await visible('m2-app-browser-fixture');
  assert.equal(posted.length, 3); assert.deepEqual(posted[1], posted[2]); assert.notEqual(posted[0].key, posted[1].key);
  await shot('04-receipt');
  await page.getByRole('button', { name: '申请记录', exact: false }).click(); await visible('申请记录暂未开放');
  await page.getByRole('button', { name: '审批中心', exact: false }).click(); await visible('审批中心暂未开放');
  await page.getByRole('button', { name: '空间管理', exact: false }).click(); await visible('空间管理暂未开放');
  assert.equal(calls.some(c => /GET \/api\/m2\/applications|cancel|approve|reject/.test(c)), false);
  await page.getByRole('button', { name: '退出 M2' }).click(); await login('reviewer'); await visible('公共教室101');
  await page.getByRole('button', { name: '提交回执', exact: true }).click(); await visible('当前标签页暂无提交回执');
  await page.getByRole('button', { name: '教室查询', exact: true }).click();
  await page.locator('.m2-room-card').first().getByRole('button').click(); await visible('当前账号没有申请权限，可查看教室与开放时间。');
  assert.equal(await page.getByLabel('使用用途', { exact: true }).count(), 0);
  await page.getByRole('button', { name: '教室查询', exact: true }).click();
  await page.getByRole('button', { name: '返回教室列表' }).click();
  expire = true; await page.getByRole('button', { name: '查询教室', exact: true }).click();
  await page.getByRole('heading', { name: 'M2 账号登录' }).waitFor();
  assert.equal(await page.evaluate(() => sessionStorage.getItem('token')), 'platform-untouched');
  expire = false; await page.setViewportSize({ width: 390, height: 844 });
  await shot('05-mobile-login');
  await login('applicant'); await visible('申请已提交');
  await shot('06-mobile-receipt');
  assert.equal(await page.evaluate(() => document.documentElement.scrollWidth <= innerWidth), true, 'mobile must not overflow');
  assert.deepEqual(errors, []);
  console.log('PASS: browser contract acceptance — login, filters, pagination, stale response, errors, permissions, validation, replay after refresh, receipt isolation, pending features, mobile layout.');
} finally { await context.close(); await browser.close(); await vite.close(); }
