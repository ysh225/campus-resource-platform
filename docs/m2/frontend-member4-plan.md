# 成员4前端规划、需求与代码导航

**负责人：施烨｜范围：M2业务前端、D2空间管理页面｜更新：2026-10-29**

本文件依据[README成员分工](../../README.md)和[需求基线](../requirements/baseline.md)，整理当前本地版本中的前端工作。各文件路径均相对项目根目录，表格中的链接可直接打开源码。

## 1. 前端需求

M2对应需求基线中的 `M2-01`，D2对应 `D2-01`；`M2-FE-*`、`D2-FE-*`是前端实施方案中的细分编号。

| 需求编号 | 功能需求 | 页面表现与验收要点 | 当前状态 |
| --- | --- | --- | --- |
| M2-FE-01 | 登录与身份展示 | 登录、恢复会话、退出；展示申请资格；登录失败或会话失效有提示 | 已实现 |
| M2-FE-02 | 教室查询与详情 | 按楼栋编码、最低容量筛选；分页；查看容量、所属范围及每周开放时间；处理加载、空结果和错误 | 已实现 |
| M2-FE-03 | 申请表与提交前核对 | 填写日期、时段、人数和用途；展示条件检查结果与审批流程；表单修改后重新核对 | 已实现 |
| M2-FE-04 | 申请提交与回执 | 提交期间防重复点击；结果不明时保留原请求和幂等键重试；展示申请编号和创建时状态 | 已实现 |
| M2-FE-05 | 申请记录、撤销、审批及历史入口 | 当前只展示待接入说明；后续需要真实记录、详情、撤销确认及审批交互 | 业务页面待实现 |
| D2-FE-01 | 空间管理入口 | 当前只展示能力说明；后续需要楼栋、教室、座位、插座属性、开放时间及管理范围的维护页面 | 管理页面待实现 |

当前完成的是“登录 → 教室查询 → 填写申请 → 条件与流程核对 → 提交 → 回执”的前端流程。回执是提交时的固定快照，不能当作实时申请记录；审批流程展示也不等于已实现通过、驳回等操作。

## 2. 前端开发规划

| 阶段 | 前端工作 | 完成标准 | 状态 |
| --- | --- | --- | --- |
| 第一阶段：查询与申请 | 组件拆分、M2请求适配、教室查询、申请表、确认提交、回执及错误反馈 | 页面流程可操作；表单变更使旧核对失效；重复点击不重复发送；未知结果可沿用原键恢复 | 已实现 |
| 第二阶段：申请记录与撤销 | 本人记录、状态筛选、分页、详情、进度展示及撤销确认 | 从接口读取当前状态；撤销成功后刷新；失败时保留明确反馈 | 待接口接入 |
| 第三阶段：审批与历史 | 待办、已办、申请详情、通过/驳回意见及操作结果 | 按权限提供入口；处理中锁定操作；冲突或状态变化后重新查询 | 待接口接入 |
| 第四阶段：D2空间页面 | 楼栋/教室信息、座位与插座属性、开放时间及管理范围的查询和维护 | 表单校验、加载、空态、失败反馈齐全；维护操作按权限展示 | 待实现 |
| 持续完善：前端体验 | 窄屏适配、长文本、慢请求、会话过期与恢复交互 | 新页面延续现有组件风格，关键行为有对应验证 | 随功能推进 |

后续页面在接口契约明确后实施。现有 `M2-FE-05`、`D2-FE-01`保留为入口及边界说明，实际业务开发时再细分需求编号与验收场景，避免把占位说明计为完整功能。

## 3. 前端技术框架

| 技术或机制 | 当前用途 | 配置或代码位置 |
| --- | --- | --- |
| Vue 3.5.16 | 单文件组件，使用 `script setup`；通过 `ref/reactive/computed/watch`管理页面状态 | [package.json](../../frontend/package.json)、[main.js](../../frontend/src/main.js)、各Vue组件 |
| Vue Router 4.5.1 | 将 `/m2`映射到M2入口；模块内标签页由 `Index.vue`中的 `view`切换 | [router.js](../../frontend/src/router.js)、[Index.vue][index] |
| Vite 6.3.5 | 开发热更新、前端资源构建及开发请求代理 | [vite.config.js](../../frontend/vite.config.js)、[package.json](../../frontend/package.json) |
| 原生 Fetch | 统一发送 `/api/m2`请求，处理令牌、超时、HTTP状态及业务错误 | [api.js][api] |
| JavaScript业务模块 | 处理时间、表单提示、申请资格展示、提交与恢复逻辑 | [domain.js][domain]、[submission.js][submission] |
| sessionStorage | 保存M2会话令牌、按账号区分的重试信息及最近回执 | [api.js][api]、[submission.js][submission] |
| CSS与媒体查询 | 页面布局、卡片、表单、状态提示和手机适配；样式限定在 `.m2-workspace` | [m2.css][css] |
| Node内置测试工具 | 验证请求适配、时间规则和提交恢复行为 | [frontend/tests/](../../frontend/tests/) |

Vue、路由和Vite来自团队已有工程；本轮在此基础上新增M2组件和业务模块。当前组件状态直接用Vue管理，没有引入Pinia、Axios或Element Plus。

前端职责分层如下：

```text
router.js → Index.vue：会话、模块导航与页面协调
                ├─ LoginPanel.vue：登录输入
                ├─ RoomExplorer.vue：查询与详情
                │      └─ ApplicationForm.vue：填写、核对、确认
                ├─ ReceiptPanel.vue：提交回执
                └─ PendingPanel.vue：待接入功能说明

组件 → domain.js：时间与表单规则提示
组件 → api.js：接口请求、令牌与错误处理
申请提交 → submission.js → api.js：原请求、幂等键与恢复
页面样式 → m2.css
```

## 4. 前端代码目录与功能定位

### 4.1 目录结构

```text
frontend/
├─ package.json                 # 前端依赖及运行命令
├─ vite.config.js               # Vite与开发代理配置
├─ src/
│  ├─ main.js                   # Vue应用入口
│  ├─ App.vue                   # 公共页面外壳
│  ├─ router.js                 # 路由，包含/m2
│  └─ modules/m2/
│     ├─ Index.vue              # M2总入口
│     ├─ api.js                 # M2接口适配
│     ├─ domain.js              # 时间、资格及表单提示
│     ├─ submission.js          # 提交与恢复
│     ├─ m2.css                 # M2样式
│     └─ components/
│        ├─ LoginPanel.vue      # 登录
│        ├─ RoomExplorer.vue    # 教室查询与详情
│        ├─ ApplicationForm.vue # 申请表与提交前核对
│        ├─ ReceiptPanel.vue    # 提交回执
│        └─ PendingPanel.vue    # 待接入功能说明
└─ tests/
   ├─ m2-api.test.js            # 请求适配验证
   ├─ m2-domain.test.js         # 时间与规则验证
   ├─ m2-submission.test.js     # 提交恢复验证
   ├─ m2-browser.mjs           # 浏览器交互验证
   └─ m2-integration.mjs       # 页面与实际接口联调
```

D2空间管理组件后续拟放在 `frontend/src/platform/space/`，**该目录当前尚未创建**。当前M2标签页中的“空间管理”由 `PendingPanel.vue`展示待接入说明。

### 4.2 按功能查代码

| 要讲解或修改的功能 | 打开文件 | 重点函数或变量 | 对应需求 |
| --- | --- | --- | --- |
| 会话恢复、身份信息、退出及标签页切换 | [Index.vue][index] | `restore`、`loadInfo`、`login`、`logout`、`tabs/view` | M2-FE-01 |
| 账号密码输入、登录按钮与失败提示 | [LoginPanel.vue][login] | `username/password`、`login` | M2-FE-01 |
| 楼栋/容量筛选、分页、详情、开放时间 | [RoomExplorer.vue][rooms] | `search`、`select`、`searchVersion/detailVersion`，防止旧响应覆盖新结果 | M2-FE-02 |
| 日期、人数、时段、用途、核对与确认 | [ApplicationForm.vue][form] | `form`、`check`、`submit`、`revision`和表单`watch` | M2-FE-03 |
| 北京时间、可选时段、表单规则提示 | [domain.js][domain] | `buildApplication`、`beijingDate`、`timeChoices`、`formatTime`、`canApplyToRoom` | M2-FE-02/03 |
| 请求地址、M2令牌、超时和错误 | [api.js][api] | `createM2Api`、`request`、`M2ApiError`；M2令牌与公共平台令牌分开 | M2-FE-01～04 |
| 防重复提交、未知结果重试、刷新恢复 | [submission.js][submission] | `createSubmission`、`submit`、`persist`、`unresolved`、`startNew` | M2-FE-04 |
| 申请编号、提交时状态、审批环节快照 | [ReceiptPanel.vue][receipt] | `receipt`、`statusLabels`、`formatTime` | M2-FE-04 |
| 申请记录、审批中心、空间管理待接入说明 | [PendingPanel.vue][pending] | `view`、`eligibility` | M2-FE-05、D2-FE-01 |
| 配色、布局、卡片、手机适配 | [m2.css][css] | `.m2-workspace`及媒体查询 | 各页面共用 |

### 4.3 需求与验证文件

| 查找内容 | 文件 |
| --- | --- |
| 我的前端分工 | [README.md](../../README.md)中的成员4 |
| M2与D2需求来源 | [docs/requirements/baseline.md](../requirements/baseline.md)中的M2-01、D2-01 |
| 本轮前端细分需求与验收标准 | [docs/m2/frontend-plan.md](frontend-plan.md) |
| 请求、令牌隔离、异常处理验证 | [m2-api.test.js](../../frontend/tests/m2-api.test.js) |
| 时间、容量、用途及资格提示验证 | [m2-domain.test.js](../../frontend/tests/m2-domain.test.js) |
| 重复点击、原键重试、恢复信息验证 | [m2-submission.test.js](../../frontend/tests/m2-submission.test.js) |
| 页面交互、窄屏与异常场景验证 | [m2-browser.mjs](../../frontend/tests/m2-browser.mjs) |

[index]: ../../frontend/src/modules/m2/Index.vue
[login]: ../../frontend/src/modules/m2/components/LoginPanel.vue
[rooms]: ../../frontend/src/modules/m2/components/RoomExplorer.vue
[form]: ../../frontend/src/modules/m2/components/ApplicationForm.vue
[receipt]: ../../frontend/src/modules/m2/components/ReceiptPanel.vue
[pending]: ../../frontend/src/modules/m2/components/PendingPanel.vue
[api]: ../../frontend/src/modules/m2/api.js
[domain]: ../../frontend/src/modules/m2/domain.js
[submission]: ../../frontend/src/modules/m2/submission.js
[css]: ../../frontend/src/modules/m2/m2.css
