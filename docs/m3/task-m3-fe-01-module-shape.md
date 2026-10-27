# TASK-M3-FE-01 模块形状设计

> 状态：架构草案，不含实现代码。
>
> 基线：`docs/m3/frontend-plan.md` v0.2，第 3.2、4.12、5、6.3、9 节。
>
> 约束：复用 `frontend/src/shared/api.js`，本任务不修改公共封装；`tickets.js` 只封装 M3 业务 API；共享错误映射不得散落到页面。

## 1. 方案、影响范围与验收标准

### 1.1 方案

采用五层但不超过三条主要调用链的形状：

1. `Index.vue` 和 M3 子路由负责页面壳、导航和子路由出口。
2. 页面负责业务数据、草稿、异步生命周期和组件事件编排。
3. `TicketStatus`、`TicketForm`、`TicketTimeline`、`AssignmentDialog` 等展示组件只拥有局部交互状态。
4. `tickets.js` 只把 M3 业务操作映射到路径、HTTP 方法和请求体，直接调用现有 `request()`。
5. `m3ErrorPolicy.js` 独立完成失败语义与恢复建议映射；`useM3Request.js` 统一执行请求生命周期和失败呈现，不解析业务路径。

状态目录按 `frontend-plan.md` 3.2 建立，但只作为界面占位契约。**状态名称、转换规则和业务错误码均以 `Q-M3-05` 结论为准。**

### 1.2 影响范围

本轮只新增本文档，不修改任何源文件。

后续实现预计涉及：

| 范围 | 预计变化 | 评审要求 |
|---|---|---|
| `frontend/src/modules/m3/` | 新增页面、组件、路由表、状态目录、错误策略和请求控制器 | M3 负责人评审 |
| `frontend/src/router.js` | 接入 M3 子路由表 | 公共文件，需相关方评审 |
| `frontend/src/shared/api.js` | 本轮不改；完整错误映射需要另立任务评审 | 公共层评审，不能由本任务顺手修改 |
| `frontend/tests/m3/` | 后续测试所在目录；测试工具尚未确认 | 与成员 2、4 协商 |

### 1.3 本设计的验收标准

- 模块依赖无环，四个组件不直接调用 `tickets.js` 或 `shared/api.js`。
- `tickets.js` 只包含 M3 业务 API 函数，不包含令牌、请求头、`fetch`、路由跳转或错误分类。
- 四个组件的 props、emits、内部状态和“不负责事项”明确，同一业务状态只有一个写入者。
- 401、403、404、409、503 的映射集中在独立模块，页面和组件只消费语义化反馈。
- 所有状态相关设计使用 3.2 的八个建议值，并明确“以 `Q-M3-05` 结论为准”。
- 现有 `shared/api.js` 不保留 HTTP 状态码这一硬化问题被显式保留为阻塞，不以错误文案猜测状态。

## 2. 模块目录与依赖图

### 2.1 在 6.3 节目录上的增量

```text
frontend/src/modules/m3/
├── Index.vue
├── routes.js
├── pages/
│   ├── CreateTicket.vue
│   ├── MyTickets.vue
│   ├── TicketDetail.vue
│   ├── AssignedTickets.vue
│   └── TicketManagement.vue
├── components/
│   ├── TicketStatus.vue
│   ├── TicketForm.vue
│   ├── TicketTimeline.vue
│   └── AssignmentDialog.vue
├── api/
│   └── tickets.js
├── domain/
│   └── ticketStatus.js
├── errors/
│   └── m3ErrorPolicy.js
└── interaction/
    └── useM3Request.js
```

相对 6.3 新增的 `routes.js`、`domain/`、`errors/`、`interaction/` 仍归 M3 所有：

- `routes.js` 让 M3 子路由有单一来源，公共 `router.js` 只需接入一次。
- `ticketStatus.js` 避免状态标签、颜色和筛选项在多个页面手工同步。
- `m3ErrorPolicy.js` 是 `M3-FE-12` 的独立错误映射边界。
- `useM3Request.js` 统一加载、重复提交保护和失败呈现，避免每个页面复制同一段 `try/catch/loading/submitting`。

### 2.2 依赖图

```mermaid
flowchart TD
    PublicRouter["frontend/src/router.js<br/>公共文件，后续接入需评审"]
    M3Routes["m3/routes.js"]
    M3Index["m3/Index.vue<br/>M3 页面壳"]
    Pages["m3/pages/*<br/>业务编排"]
    Components["m3/components/*<br/>受控展示与局部交互"]
    Request["m3/interaction/useM3Request.js<br/>请求生命周期"]
    ErrorPolicy["m3/errors/m3ErrorPolicy.js<br/>失败语义与恢复建议"]
    TicketApi["m3/api/tickets.js<br/>M3 业务 API 门面"]
    StatusDomain["m3/domain/ticketStatus.js<br/>状态契约与展示元数据"]
    SharedApi["frontend/src/shared/api.js<br/>唯一 HTTP 封装，本轮不改"]
    M3Backend["M3 后端 API"]

    PublicRouter --> M3Routes
    M3Routes --> M3Index
    M3Index --> Pages
    Pages --> Components
    Pages --> Request
    Pages --> TicketApi
    Pages --> StatusDomain
    Request --> ErrorPolicy
    TicketApi --> SharedApi
    SharedApi --> M3Backend
    Components --> StatusDomain
    ErrorPolicy -. "需要可信的 httpStatus / businessCode" .-> SharedApi
```

依赖方向固定如下：

- `components/` 不导入 `pages/`、`api/`、`errors/`、`interaction/` 或 `shared/api.js`。
- `api/tickets.js` 不导入 Vue、页面、路由、状态目录或错误策略。
- `errors/m3ErrorPolicy.js` 是纯策略模块，不导入 Vue、路由、页面或 `tickets.js`。
- `interaction/useM3Request.js` 不导入 `tickets.js`，页面把具体业务操作作为函数传入。
- `pages/` 是唯一同时持有页面业务数据、草稿和异步生命周期的层。
- `router.js` 对 M3 子路由的接入属于公共文件改动，必须单独评审。

## 3. 调用者视图

### 3.1 页面加载详情

```js
const detailRequest = useM3Request();

async function loadTicket() {
  const result = await detailRequest.run(() => getTicket(ticketId.value));
  if (result.outcome === 'success') {
    ticket.value = result.data;
  }
}
```

页面不需要解析 401、403、404、409、503；它读取 `detailRequest.failure` 的语义化呈现结果，并渲染统一的失败区域。

### 3.2 表单提交

```vue
<TicketForm
  v-model="draft"
  :room-options="roomOptions"
  :category-options="categoryOptions"
  :field-errors="createRequest.fieldErrors"
  :submitting="createRequest.pending.value"
  @submit="submitTicket"
/>
```

```js
const createRequest = useM3Request();

async function submitTicket(input) {
  const result = await createRequest.run(() => createTicket(input));
  if (result.outcome === 'success') {
    router.push({
      name: 'm3-ticket-detail',
      params: { ticketId: result.data.id },
    });
  }
}
```

失败时页面不清空 `draft`，也不把 `pending` 当成服务端幂等保证。重复点击由 `useM3Request.run()` 在客户端阻止，后端仍必须独立保证请求安全。

### 3.3 派单弹窗

页面持有弹窗开关、维修人员候选、派单草稿和异步状态；`AssignmentDialog` 只编辑草稿并发事件。只有派单请求返回成功，页面才关闭弹窗并重新读取工单详情。

## 4. 关键类型与状态契约

以下类型是前端契约草案，正式字段仍需 API 评审。

```text
TicketStatusCode =
  SUBMITTED
  | ASSIGNED
  | ACCEPTED
  | IN_PROGRESS
  | PENDING_ACCEPTANCE
  | REWORK_REQUIRED
  | COMPLETED
  | CANCELLED

TicketPage<T> = {
  items: readonly T[]
  total: number
  page: number
  size: number
}

TicketSummary = {
  id: string
  ticketNo: string
  roomId: string
  status: string
  createdAt: string
  ...按正式契约确认的展示字段
}

TicketDetail = TicketSummary & {
  ...按 API-M3-03 正式契约确认的详情字段
}
```

`SUBMITTED`、`ASSIGNED`、`ACCEPTED`、`IN_PROGRESS`、`PENDING_ACCEPTANCE`、`REWORK_REQUIRED`、`COMPLETED`、`CANCELLED` 来自 3.2 节。**状态名称、转换规则及业务错误码以 `Q-M3-05` 结论为准。** 前端不自行生成状态转换表，也不因为某个按钮点击成功而先改本地状态；成功后重新读取后端权威详情。

### 4.1 `domain/ticketStatus.js`

```text
TICKET_STATUS_CODES
isTicketStatusCode(value: unknown): boolean
presentTicketStatus(value: unknown): {
  code: string
  label: string
  tone: 'neutral' | 'active' | 'warning' | 'success' | 'muted'
  known: boolean
}
```

边界：

- 这里是 3.2 状态值和展示元数据的单一来源。
- 遇到契约外状态时返回保守的未知状态，不静默映射为 `COMPLETED` 或其他正常状态。
- 不定义允许操作或状态转换；这些内容等待 `Q-M3-05`。

## 5. 四组件接口

### 5.1 `TicketStatus.vue`

| 项目 | 契约 |
|---|---|
| props | `status: string`；`overdue?: boolean`；`escalationLevel?: number \| null` |
| emits | 无 |
| 内部状态 | 无 |
| 单一写入者 | 父页面；组件只渲染 `status` 和独立展示字段 |
| 不负责 | 状态转换、权限判断、超时计算、请求、错误映射 |

`status` 接收 `string` 而非只接收枚举，是为了让未知服务端值可见并安全降级。`overdue` 和 `escalationLevel` 只展示后端事实，不能由当前状态推导。

**工单状态含义与允许操作以 `Q-M3-05` 结论为准。**

### 5.2 `TicketForm.vue`

| 项目 | 契约 |
|---|---|
| props | `modelValue: TicketDraft`；`roomOptions: readonly RoomOption[]`；`categoryOptions: readonly TicketCategoryOption[]`；`optionsLoading?: boolean`；`optionsFailure?: M3FailurePresentation \| null`；`fieldErrors?: Readonly<Record<string, string>>`；`submitting: boolean`；`disabled?: boolean` |
| emits | `update:modelValue(value: TicketDraft)`；`submit(value: TicketDraft)`；`cancel()`；`retry-options()` |
| 内部状态 | `touchedFields`、`attemptedSubmit`；本地校验结果由 `modelValue` 和字段规则派生 |
| 单一写入者 | 页面持有草稿；组件只通过 `update:modelValue` 请求修改 |
| 不负责 | 调用 API、跳转、全局提交锁、HTTP 错误分类、加载空间/类别本身 |

边界说明：

- 只有本地校验通过后才 emit `submit`；父页面和 `useM3Request` 共同保证重复触发不会启动第二个 in-flight 请求。
- `fieldErrors` 由页面把正式契约中的字段错误传回，组件只显示，不自行猜业务错误码。
- 提交失败时父页面保留同一个 `modelValue`，因此用户输入不会丢失。
- 报修对象、故障类别、描述长度和必填规则分别以 `Q-M3-01`、`Q-M3-02` 及正式契约为准。

### 5.3 `TicketTimeline.vue`

| 项目 | 契约 |
|---|---|
| props | `entries: readonly TicketTimelineEntry[]`；`loading: boolean`；`emptyMessage?: string` |
| emits | 无 |
| 内部状态 | 无业务状态；未来如需折叠长文本，可增加仅影响视觉的 `expandedEntryIds` |
| 单一写入者 | 页面从 `API-M3-03` 详情响应取得已授权条目 |
| 不负责 | 拉取数据、权限裁剪、条目排序、状态推导、错误映射、预约限制解除判断 |

`entries` 为空且 `loading=false` 才表示后端返回空时间线。请求失败由页面展示共享失败反馈，不能渲染成“暂无处理记录”。

### 5.4 `AssignmentDialog.vue`

| 项目 | 契约 |
|---|---|
| props | `open: boolean`；`ticketNo: string \| null`；`modelValue: AssignmentDraft`；`technicians: readonly TechnicianOption[]`；`techniciansLoading?: boolean`；`techniciansFailure?: M3FailurePresentation \| null`；`fieldErrors?: Readonly<Record<string, string>>`；`submitting: boolean`；`submitFailure?: M3FailurePresentation \| null` |
| emits | `update:open(open: boolean)`；`update:modelValue(value: AssignmentDraft)`；`confirm(value: AssignmentDraft)`；`retry-technicians()` |
| 内部状态 | `touchedFields`、`attemptedSubmit` |
| 单一写入者 | 页面持有开关、候选人员、派单草稿和异步状态 |
| 不负责 | 查询维修人员、调用派单 API、成功后关闭弹窗、权限判断、错误分类、硬编码账号 |

边界说明：

- `update:open(false)` 只表达用户请求关闭；请求成功是否关闭由页面决定。
- 失败时父页面保留草稿和弹窗上下文，`submitFailure` 只负责呈现语义化反馈。
- 维修人员候选来自 `API-D1-02`，最终来源和服务归属以 `Q-M3-08` 为准。
- 前端隐藏或禁用派单入口不替代后端授权。

## 6. `api/tickets.js` 函数签名

`tickets.js` 只封装 5.2 节列出的 M3 业务 API。所有函数直接调用 `request(path, options)`；不导出通用 `get/post`，不重建 HTTP 客户端，不处理令牌、请求头、响应解包、路由或错误映射。

| 签名 | 方法/路径 | 返回 |
|---|---|---|
| `createTicket(input: CreateTicketInput)` | `POST /api/m3/tickets` | `Promise<TicketCreated>` |
| `listMyTickets(query?: TicketListQuery)` | `GET /api/m3/tickets/mine` | `Promise<TicketPage<TicketSummary>>` |
| `getTicket(ticketId: string)` | `GET /api/m3/tickets/{ticketId}` | `Promise<TicketDetail>` |
| `listManagedTickets(query?: TicketListQuery)` | `GET /api/m3/tickets` | `Promise<TicketPage<TicketSummary>>` |
| `listAssignedTickets(query?: TicketListQuery)` | `GET /api/m3/tickets/assigned` | `Promise<TicketPage<TicketSummary>>` |
| `assignTicket(ticketId: string, input: AssignTicketInput)` | `POST /api/m3/tickets/{ticketId}/assign` | `Promise<TicketMutationResult>` |
| `acceptTicket(ticketId: string)` | `POST /api/m3/tickets/{ticketId}/accept` | `Promise<TicketMutationResult>` |
| `startTicket(ticketId: string)` | `POST /api/m3/tickets/{ticketId}/start` | `Promise<TicketMutationResult>` |
| `addWorkLog(ticketId: string, input: AddWorkLogInput)` | `POST /api/m3/tickets/{ticketId}/work-logs` | `Promise<TicketMutationResult>` |
| `finishTicket(ticketId: string, input: FinishTicketInput)` | `POST /api/m3/tickets/{ticketId}/finish` | `Promise<TicketMutationResult>` |
| `inspectTicket(ticketId: string, input: InspectTicketInput)` | `POST /api/m3/tickets/{ticketId}/inspect` | `Promise<TicketMutationResult>` |
| `reviewTicket(ticketId: string, input: ReviewTicketInput)` | `POST /api/m3/tickets/{ticketId}/review` | `Promise<TicketMutationResult>` |
| `cancelTicket(ticketId: string, input: CancelTicketInput)` | `POST /api/m3/tickets/{ticketId}/cancel` | `Promise<TicketMutationResult>` |

`cancelTicket` 只有在 `Q-M3-04` 确认取消纳入范围后才接入页面。`TicketMutationResult` 的具体成功字段等待正式契约；页面不得根据请求参数拼造成功详情，成功后可重新调用 `getTicket()` 获取权威状态。

`TicketListQuery` 的草稿形状：

```text
TicketListQuery = {
  page?: number
  size?: number
  status?: string
  roomId?: string
  assignedTo?: string
  overdue?: boolean
  escalated?: boolean
}
```

其中 `status` 的合法值和筛选规则**以 `Q-M3-05` 结论为准**；`assignedTo`、`overdue`、`escalated` 只有在后端正式支持对应查询后才能使用。

`tickets.js` 内部可以保留一个只拼接查询参数的私有辅助函数，但它不拥有任何通用传输策略。

## 7. 共享错误映射边界

### 7.1 模块职责

`errors/m3ErrorPolicy.js` 是 `M3-FE-12` 的唯一错误分类策略。它把传输层失败解释成页面可消费的语义结果，不渲染组件、不导航、不发请求，也不导入任何页面。

```text
M3ErrorKind =
  LOGIN_REQUIRED
  | FORBIDDEN
  | NOT_FOUND
  | CONFLICT
  | UNAVAILABLE
  | NETWORK
  | UNKNOWN

M3Recovery =
  SIGN_IN
  | GO_BACK
  | REFRESH_RESOURCE
  | CHECK_THEN_RETRY
  | RETRY
  | NONE

M3Failure = {
  kind: M3ErrorKind
  message: string
  retryable: boolean
  recovery: M3Recovery
}

M3FailurePresentation = {
  title: string
  message: string
  recovery: M3Recovery
  recoveryLabel?: string
}

normalizeM3Failure(error: unknown): M3Failure
presentM3Failure(failure: M3Failure): M3FailurePresentation
```

### 7.2 映射契约

| 传输层事实 | `kind` | 恢复建议 | 页面约束 |
|---|---|---|---|
| HTTP 401 | `LOGIN_REQUIRED` | `SIGN_IN` | 不显示操作成功；不得依赖检查 token 是否消失来反推 401 |
| HTTP 403 | `FORBIDDEN` | `NONE` 或回到有权访问的列表 | 不重复尝试越权动作；隐藏按钮不能替代后端授权 |
| HTTP 404 | `NOT_FOUND` | `GO_BACK` | 不渲染伪造的空详情或成功结果 |
| HTTP 409 | `CONFLICT` | `REFRESH_RESOURCE` | 保留用户未提交内容，重新获取权威状态，不自动重放写操作 |
| HTTP 503 | `UNAVAILABLE` | `RETRY` | 显示服务暂不可用，不得显示成功 |
| 网络失败 | `NETWORK` | `CHECK_THEN_RETRY` | 写操作结果不确定时，先让用户核查，不盲目重复创建或派单 |
| 未识别错误 | `UNKNOWN` | `NONE` | 可展示服务端安全消息或通用失败提示 |

业务错误码如何进一步细分，**以 `Q-M3-05` 结论为准**。策略模块不能通过解析中文或英文错误文案猜测 HTTP 状态。

### 7.3 与页面、`tickets.js`、公共封装的边界

- 页面不得包含 401/403/404/409/503 到文案或动作的映射表。
- `tickets.js` 不捕获并改写业务错误，只让失败向调用方传播。
- `useM3Request` 调用错误策略并保存 `failure`，不自行判断 409 或 503。
- `m3ErrorPolicy.js` 只输出恢复建议；登录跳转、返回列表和刷新详情由页面壳或页面按建议执行。
- 成功结果和失败结果不能同时成立；失败路径不执行成功回调、成功跳转或成功提示。

### 7.4 现有公共封装的硬阻塞

现有 `frontend/src/shared/api.js` 的实际行为是：

- 成功时返回 `body.data`。
- 非 2xx 时抛出普通 `Error(body.message || ...)`。
- HTTP 401 时移除本地 token。
- 不保留 `httpStatus`、业务 `code` 或稳定的网络失败标记。

因此，在本轮“不改公共封装”的约束下：

1. `m3ErrorPolicy.js` 的接口和映射表可以评审、设计和单测。
2. 真实运行时无法可靠区分 401、403、404、409、503；完整 `M3-FE-12` 行为仍阻塞。
3. `AC-M3-FE-13` 不能标记为已满足。
4. 不能通过文案匹配、检查 token 是否被删除或在 `tickets.js` 重建 `fetch` 来绕过阻塞。

解除阻塞的最小前置条件是公共层另行评审并提供一个稳定错误契约，使 M3 能拿到 `httpStatus`、业务 `code`、`message` 以及可区分的网络失败。该公共封装变更不属于本任务授权范围。

### 7.5 `interaction/useM3Request.js`

每次异步关注点创建独立控制器，不建立全局 M3 请求 store。

```text
useM3Request(options?: {
  onRecovery?: (recovery: M3Recovery) => void | Promise<void>
}): {
  pending: Ref<boolean>
  failure: Ref<M3FailurePresentation | null>
  fieldErrors: Ref<Record<string, string>>
  run<T>(
    operation: () => Promise<T>,
    hooks?: { onSuccess?: (value: T) => void | Promise<void> }
  ): Promise<
    | { outcome: 'success'; data: T }
    | { outcome: 'failure'; failure: M3FailurePresentation }
    | { outcome: 'busy' }
  >
  clear(): void
}
```

边界：

- `run()` 在已有 in-flight 请求时返回 `busy`，不启动第二个请求。
- 失败时调用 `normalizeM3Failure` 和 `presentM3Failure`，保存呈现结果并调用可选的恢复动作回调。
- `onRecovery` 由页面或 M3 页面壳注入；控制器本身不导入 vue-router。
- 它不导入 `tickets.js`、不拼接 URL、不读取 token、不自动重试写操作。
- 每个列表、详情、表单和弹窗操作拥有自己的控制器，避免不同页面请求的 `pending` 相互阻塞。

## 8. 路由与页面壳

`Index.vue` 作为 M3 页面壳，负责 M3 导航、标题和 `RouterView`，不替子页面发业务请求。`routes.js` 建议声明以下子路由，路径和角色准入在实现前与公共路由负责人、`Q-M3-07` 共同确认：

| name | 页面 | 责任 |
|---|---|---|
| `m3-ticket-create` | `CreateTicket.vue` | 创建报修 |
| `m3-ticket-mine` | `MyTickets.vue` | 我的报修 |
| `m3-ticket-detail` | `TicketDetail.vue` | 详情、时间线和后续角色操作 |
| `m3-ticket-assigned` | `AssignedTickets.vue` | 维修人员任务 |
| `m3-ticket-manage` | `TicketManagement.vue` | 物业工单管理与派单入口 |

公共 `frontend/src/router.js` 目前直接导入 `Index.vue`。后续若要使用嵌套子路由，需要将其改为接入 `modules/m3/routes.js`；这是公共文件改动，必须由相关方评审。前端路由准入只改善体验，每个受保护 API 仍必须由后端独立认证和授权。

## 9. 状态所有权表

| 状态/职责 | 唯一所有者 | 其他模块边界 |
|---|---|---|
| 页面数据、空态、失败态、请求生命周期 | 页面 | 组件只消费 props |
| 表单草稿 | 页面 | `TicketForm` 受控编辑并 emit 变更 |
| 表单 touched 与本地字段校验状态 | `TicketForm` | 服务端字段错误由页面传入 |
| 派单草稿与弹窗开关 | 页面 | `AssignmentDialog` 受控编辑并 emit 变更 |
| 维修人员候选 | 页面，经 D1 业务封装获取 | 弹窗不直接请求 D1 |
| 时间线条目 | 后端详情响应 | `TicketTimeline` 只展示 |
| 工单状态枚举与展示元数据 | `domain/ticketStatus.js` | 组件从单一来源派生 |
| 状态转换与允许操作 | 等待 `Q-M3-05` 正式结论 | 前端不自行生成业务状态机 |
| HTTP 令牌、请求头、响应解包 | `shared/api.js` | `tickets.js` 只调用，不复制 |
| M3 业务 API 路径和方法 | `api/tickets.js` | 页面不拼 M3 URL |
| 错误语义与恢复建议 | `errors/m3ErrorPolicy.js` | 页面和组件不重复映射 |
| 重复提交保护与请求呈现 | 每请求独立的 `useM3Request` | 不作为后端幂等保证 |

## 10. 合成决策

- 基线采用候选 B（gamma）的“`useM3Request` 共享请求生命周期”形状。cross-judge 总分为 30/30，对候选 A 的 28/30；主要优势是直接覆盖 `TASK-M3-FE-01` 的共享交互职责，并减少页面重复的异步保护。
- 从候选 A 移植了状态守卫与未知状态兜底、纯错误策略只输出语义与恢复建议、以及单一状态所有者表。
- 拒绝让每个页面各自维护完整 `try/catch/loading/submitting`；它会把共享交互重新散落。
- 拒绝把所有 M3 请求状态放入全局 store；不同页面和异步关注点没有共享写入需求。
- 拒绝在 `tickets.js` 中统一 catch 并返回 `{ok,data,error}`；这会混合业务 API、传输失败和页面策略，也无法凭空恢复已丢失的 HTTP 状态。
- 候选 B 原稿中 `useM3Request -> tickets.js` 的依赖箭头和未定义的 `M3RunResult` 已在本文修正：页面同时依赖控制器和业务 API，控制器不导入业务 API，结果使用明确的 success/failure/busy 联合。

## 11. 需求追踪

| 需求/任务 | 设计位置 | 后续行为验证 |
|---|---|---|
| `TASK-M3-FE-01` / `M3-FE-12` | `Index.vue`、`routes.js`、`useM3Request.js`、`m3ErrorPolicy.js` | 加载、空态、失败、重复点击保护；五类 HTTP 映射在公共错误契约满足后验证 |
| `M3-FE-01` / `TASK-M3-FE-02` | `TicketForm.vue`、`CreateTicket.vue` | 本地校验阻止无效提交；失败保留草稿 |
| `M3-FE-03` / `TASK-M3-FE-04` | `TicketStatus.vue`、`TicketTimeline.vue`、`TicketDetail.vue` | 显示后端真实状态与授权时间线；404/403 不伪造详情 |
| `M3-FE-05` / `TASK-M3-FE-06` | `AssignmentDialog.vue`、`TicketManagement.vue` | 成功后刷新权威状态；403/409 不显示派单成功 |
| `M3-FE-07` / `TASK-M3-FE-08` | 详情页后续动作区 | 返修状态与预约限制同步结果只来自后端 |
| `M3-FE-11` / `TASK-M3-FE-11` | 预留 `cancelTicket` 签名 | `Q-M3-04` 确认后才能接入页面 |

## 12. 未决问题与风险

1. 公共 `shared/api.js` 的错误契约由谁评审、何时提供可信的 `httpStatus` 和业务 `code`？在此之前 `M3-FE-12` 保持阻塞。
2. `Q-M3-05` 是否确认 3.2 的八个状态、状态转换和业务错误码？
3. `Q-M3-01`、`Q-M3-02` 是否确认报修对象、字段和本地校验规则？
4. `Q-M3-04` 是否确认取消范围和允许状态？
5. `Q-M3-07` 的正式角色和路由准入如何表达？前端守卫不能替代后端授权。
6. `Q-M3-08` 的维修人员查询最终由哪个服务提供？
7. M3 子路由接入公共 `router.js` 时，谁负责公共文件评审？

## 13. 下一步

先评审本文的组件接口、请求控制器和公共错误契约缺口；评审通过后，从 `TASK-M3-FE-01` 的页面壳、`routes.js`、`ticketStatus.js`、`m3ErrorPolicy.js` 与 `useM3Request.js` 开始建立可测试的骨架。
