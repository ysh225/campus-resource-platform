# WP-01 实施与验证摘要

## 范围

本提交完成 M3 前端的请求中反馈和 pending 自动收敛。基线是 `e0c38e0377ff73bc35e6ccc1c6fa4e64df341c0f`。

本次只修改 M3 前端：

- `frontend/src/components/RepairCard.vue`
- `frontend/src/components/RepairDesk.vue`
- `frontend/package.json`
- `frontend/package-lock.json`
- `frontend/tests/`

没有修改后端、M1、M2、数据库、Flyway、CI、Compose 或部署配置。

## 行为

`RepairCard` 在动作提交后立即显示可访问的 `role="status"`。开工和验收显示“正在等待座位服务确认…”，其他动作显示“正在提交操作，请稍候…”。按钮在请求期间禁用，重复点击不会发送第二个 POST。

`RepairDesk` 只在任意工单存在 `pendingAction` 时轮询。GET 使用 single-flight，间隔按 3、5、10、20、30 秒退避，最大间隔为 30 秒。自动检查按页面可见时间累计，最多持续 5 分钟。

达到 5 分钟上限后，页面停止 timer，保留 pending 状态和手动刷新入口。手动刷新会立即 GET，并在仍然 pending 时开启新的 5 分钟窗口。

页面隐藏时暂停 timer，恢复可见时立即检查一次。组件卸载时清理 timer、visibility listener 和迟到响应写回。

## 业务状态核对

pending 消失本身不算成功。`START` 需要看到 `IN_PROGRESS` 或更后的业务状态，`ACCEPT` 需要看到 `CLOSED`。

如果列表没有返回 pending 工单，页面保留上一份工单和核对提示。如果 pending 消失但状态未达到预期，页面显示无法确认操作结果，不显示成功。

GET 遇到 5xx 或网络错误时保留 pending 并继续退避。401 和 403 会停止自动检查，避免无意义轮询。

## 测试

新增固定开发依赖：

```text
vitest 5.1.2
@vue/test-utils 2.6.0
happy-dom 21.0.4
```

`frontend/tests/RepairDesk.test.ts` 和 `frontend/tests/RepairCard.test.ts` 覆盖无 pending 不轮询、筛选隐藏、退避、single-flight、页面生命周期、旧响应保护、5 分钟上限、请求中反馈、查询失败、状态核对、权限失败和列表缺项。

验证命令：

```powershell
cd frontend
npm.cmd test
npm.cmd run build
```

本次最终结果：

```text
Test Files  3 passed (3)
Tests       19 passed (19)
vue-tsc --noEmit passed
vite build passed
```

## 运行验证摘要

在 Windows 原生 smoke 环境、真实 Chromium、`campus_smoke` 数据库和隔离四服务中验证：

- M1 离线时开工返回 503，页面进入 pending 且不能重复提交。
- 恢复 M1 后，无需用户刷新，自动 GET 使工单收敛到 `IN_PROGRESS`。
- 页面隐藏 40 秒期间没有新增 repair GET；恢复可见后立即检查。
- 5 分钟到期后停止自动请求；继续等待没有新 GET。
- 手动刷新立即 GET，并恢复自动检查窗口。
- 离线验收显示 pendingAction=ACCEPT，切换工作台后停止轮询；重新进入后显示已关闭和保留的 5 分评分。
- 清理后四个 smoke 服务和网关为 UP，验证前端已停止，没有遗留浏览器会话。

原始截图、Network 日志和 trace 属于一次性验证材料，不进入正式提交。

## 后续边界

明确的 REJECTED、DEAD_LETTER 和 UNCERTAIN 状态仍属于 F-01 和 WP-03。本提交只消费现有 `pendingAction` 契约，不新增后端字段。

当前列表接口没有分页。如果未来增加服务端分页，pending 检查需要改为明确的 pending 查询或全量检查接口。

自动收敛最坏情况下受 30 秒最大轮询间隔影响。后台补偿可能更早完成，但页面在下一次 GET 后才会显示最终状态。
