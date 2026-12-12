# WP-05 实施与验证摘要

## 范围

本提交在 M3 工单卡片主区域始终显示 BX 单号。基线是 `c5a801aaa24463823395d4ed26cd7758d0ffc228`。

实际业务修改只有：

- `frontend/src/components/RepairCard.vue`
- `frontend/tests/RepairCard.test.ts`

`RepairTicket.reference: string` 已经存在，所以没有修改 `repair.ts`、后端、数据库、API、`RecordHeader`、`RoomPicker`、CI 或部署配置。

## 行为

`RepairCard` 在主 facts 区域显示 `BX 单号`。正常值来自后端已有 `reference` 字段。空字符串或缺失值显示“待补充”，避免卡片主区域无声空置。

原来“处理记录”中的维修单号保留。用户无需展开详情即可区分同教室工单。

教室标题、状态、操作按钮、同步提示和 WP-01 请求中反馈保持不变。

## 测试

新增五个组件测试：

1. 普通工单无需展开详情即可看到 BX。
2. 同室两张卡分别显示不同 BX。
3. pending 工单仍显示 BX。
4. 已关闭历史工单仍显示 BX、状态和评分。
5. reference 缺失时显示“待补充”。

### 定向测试

命令：

```powershell
cd frontend
npm.cmd test -- tests/RepairCard.test.ts -t "BX reference" --reporter=verbose
```

结果：

```text
Tests  5 passed | 2 skipped (7)
```

两个 skipped 不是永久禁用测试。Vitest 的 `-t "BX reference"` 只匹配 `describe('RepairCard BX reference')`，以下两个位于 `describe('RepairCard operation feedback')` 的测试因此被过滤：

- `T-10 shows accessible feedback and sends one POST during rapid start clicks`
- `uses seat-service feedback for acceptance without reporting success`

它们没有使用 `skip` 或 `todo`，并且在全量测试中执行。

### 全量测试

```text
Test Files  3 passed (3)
Tests       24 passed (24)
```

其中包含 WP-01 的操作反馈和 pending 轮询测试。

### 类型和构建

```text
vue-tsc --noEmit passed
vite build passed
51 modules transformed
```

## 浏览器验证

在 Windows 原生 smoke 栈、`campus_smoke` 数据库、5176 Vite 和真实 Chromium 中验证。

同一教室 `rep-afe3cb5071` 的两张工单在主区域分别显示：

```text
BX-000001  门锁需修理  已关闭  4 / 5
BX-000002  窗框需检修  已关闭  5 / 5
```

两张卡的“处理记录”都保持折叠。

M1 座位预约仍显示筛选条件、可预约座位和确认预约。M2 整教室预约仍显示申请教室和提交申请。M1/M2 页面没有出现 M3 的 `BX 单号` 字段。

原始截图、Network、Console、trace 和临时脚本属于一次性验证材料，不进入正式提交。

## 后续边界

同室多工单的识别现在依赖卡片正文中的 BX 单号。若后端未来无法保证 `reference` 唯一，需要单独设计稳定标识。

reference 缺失时只显示占位，不阻止工单查看和操作。后端数据完整性检查仍应在服务端完成。

WP-05 完成后停止，不包含其他工作包。
