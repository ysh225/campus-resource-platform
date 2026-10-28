# M2 后端交接说明

> 阅读对象：负责 M2 的前端 Agent，以及后续负责 M1/M2/M3 跨模块联动的 Agent。
> 维护者：黄浩洋所负责的 M2 后端开发 Agent。
> 最后核对：2026-10-28；当前阶段：独立模块开发；顺序功能点1～4已实现并验证（M2-BE-01/02/06/03），其余6项待实现。本轮已获用户授权提交推送，提交及远端状态以Git记录为准。

前端Agent优先阅读第3～5节，核对功能状态和实际接口；联动Agent优先阅读第1、3.3、6节，明确暂缓范围与未来接入信息。后续M2后端开发Agent每次交付必须按第7节同步维护本文。

## 1. 当前开发安排（优先阅读）

以课程任务书和用户最新安排为依据：先把 M2 当作独立模块，完成整教室申请、资格门槛、多级审批、驳回、主动撤销、超时自动撤销及查询等自身功能。等 M1/M2/M3 各自完成后，再由另一个 Agent 实现跨模块联动。

用户最新要求优先于仓库旧规划；任务书保留为最终需求依据，本文记录分阶段实现方式，不将任务书中的跨模块要求提前纳入当前实现。

- 当前不实现 M2→M1 占用/释放、不接 M3 维修联动，不以其他模块业务完成为 M2 开发前置条件。
- 身份已采用M2本库账号、显式权限及持久化Bearer会话；教室基础数据也已在M2本库实现。当前不调用platform/M1/M3获取身份或教室数据。
- 本地开发数据、测试替身、真实业务实现必须区分。申请资格和审批权限仍由服务端判断，不能因暂不集成统一认证就把授权交给前端。
- 预留清晰的数据标识、业务状态变化和外部能力接入位置；当前不建设跨服务重试、补偿、对账等完整机制，也不为了“预留”堆砌空表和空接口。
- 任务书中的最终跨模块要求仍保留为后续阶段待办，不将“暂缓”写成“已完成”或永久删除。
- 仓库 README、旧规划中与此阶段安排冲突的依赖顺序，不作为当前开工前置条件。未被用户改变的代码事实和其他约定仍可参考。

本文件按用户指定命名为单数 `AGENT.md`，是一份交接资料；后续任务应显式阅读它，不假定工具会像 `AGENTS.md` 一样自动加载。

## 2. 当前源码位置与运行信息

相对路径以仓库根目录为起点：

| 内容 | 位置 / 说明 |
| --- | --- |
| M2后端 | `backend/m2-service/`，Java21 / Spring Boot3.5.0 |
| Java包 | `src/main/java/edu/campus/m2/`（以下源码路径相对M2后端目录） |
| 数据库 | MySQL，M2自己的`campus_m2`库；禁止跨库读写其他模块 |
| 迁移 | `src/main/resources/db/migration/`；V1服务元数据、V2身份4张表、V3教室2张表、V4流程3张表及申请2张表；后续从V5起协调 |
| 测试 | `src/test/java/edu/campus/m2/` |
| M2前端 | 仓库`frontend/src/modules/m2/`，目前`Index.vue`为占位页 |
| 前端请求封装 | 仓库`frontend/src/shared/api.js` |
| 配置 | `src/main/resources/application.yml` |

当前机器Compose页面为`http://localhost:8090/m2`，API通过同源`/api/m2/`访问。Compose未对宿主机开放M2后端端口；源码启动默认8083，Vite开发代理也指向8083。当前数据库宿主机端口为3307；源码配置默认3306，源码运行时须按本机情况覆盖DB_URL。不要把端口或本机路径硬编码到业务页面。

当前Compose仍启动全组服务，这是已有部署方式，不表示M2独立阶段必须调用其他模块。运行命令与本机配置见仓库`docs/m2/local-deployment.md`。

独立阶段的业务验收不得依赖M1/M3/platform在线：后续需记录M2单独启动所需的数据库、配置、开发数据与命令，并验证提交、审批、撤销、超时闭环。现有`scripts/smoke.py`依赖全栈及M1，只能验证旧骨架；现有`integration-check`不计入独立业务验收，也不作为业务就绪条件。身份、教室、流程预览和提交已验证独立运行；列表/详情、实际审批操作和撤销/超时处理尚未实现。

## 3. 已实现与待实现功能台账

### 3.1 已实现（身份、教室、审批模型及提交；实际审批操作仍未实现）

| 编号 | 能力 | 实现位置 | 验证情况 |
| --- | --- | --- | --- |
| M2-BASE-01 | 服务启动和身份/version诊断 | `Application.java`、`SystemController.java` | 本地启动成功；`SystemControllerTest.exposesServiceIdentity`通过 |
| M2-BASE-02 | 本库Flyway初始化 | V1～V4迁移 | 真实MySQL升级至V4及空库重放通过，V4新增流程、申请和审批环节表 |
| M2-BASE-03 | 现存M2→M1诊断调用 | `IntegrationController.java` | 完整smoke中HTTP调用通过；仅调用M1 ping，没有任何占用逻辑 |
| M2-BASE-04 | HTTP依赖异常转换 | `ErrorHandler.java` | 源码将RestClientException映射503；依赖故障分支尚未专项验证 |
| M2-BE-01 | 本地身份、会话和授权基础 | `security/`、V2迁移、`IdentitySecurityTest`、`scripts/verify_identity.py` | H2及独立MySQL测试、隔离网络HTTP与8090复验通过，详见第4.3节 |
| M2-BE-02 | 本地教室、开放时段与申请条件 | `room/`、V3迁移、`RoomQueryTest`、`scripts/verify_rooms.py` | H2/MySQL及隔离HTTP通过，详见第4.5节 |
| M2-BE-06/03 | 流程模型、预览和事务提交 | `application/`、V4、模型/提交测试、`scripts/verify_submission.py` | H2/MySQL及隔离HTTP通过，详见4.6～4.8节 |

截至本次核对，**已实现M2身份、教室、流程预览及提交接口；尚无申请列表/详情、通过/驳回、撤销和自动超时接口**。platform的dev登录令牌与M2令牌互不通用，M2未接入统一认证。

### 3.2 独立阶段功能状态

保留上一轮规划编号，便于追踪；按本文件修正其外部依赖和验收范围。当前共10项：原01～09，加上单独拆出的11“内部时段冲突”；原10保留给后续跨模块集成，不复用其编号。

| 编号 | 功能点 | 独立阶段范围 | 当前状态 |
| --- | --- | --- | --- |
| M2-BE-01 | 独立身份、申请资格与审批权限 | 本库账号及Bearer会话、申请资格接口、本人/审批范围校验服务；禁止自审 | 已实现并验证：M2测试18项，真实MySQL复跑18项；真实申请接口接入留待后续功能 |
| M2-BE-02 | 教室与申请条件查询 | 本库教室、每周开放时段、可见范围、申请规则和条件校验；内部冲突仍属M2-BE-11 | 已实现并验证；新增23项教室测试，M2共41项在H2/MySQL通过，见4.4～4.5节 |
| M2-BE-03 | 提交申请 | 提交时重新校验，事务保存申请和全流程快照，支持同用户同键幂等 | 已实现并验证；创建201、回放200、键复用冲突409，见4.7节 |
| M2-BE-04 | 我的申请、详情、历史 | 分页/筛选、状态及审批记录，限制可见范围 | 待实现 |
| M2-BE-05 | 主动撤销 | 校验本人、可撤销状态与截止条件；仅处理M2状态，不调用M1释放 | 待实现，获批后撤销规则待定 |
| M2-BE-06 | 多级审批流程与状态模型 | 按教室归属院系选择版本化顺序流程，1～10级；校验指定人员和快照；开发示例两级 | 已实现并验证；模型的状态迁移有单元测试，尚未开放实际决策API |
| M2-BE-07 | 审批待办与已办 | 当前审批环节待办、已办及历史，限定审批范围 | 待实现 |
| M2-BE-08 | 通过与驳回 | 逐级通过、驳回原因、并发状态迁移；最终通过检查M2-BE-11，只表示M2内部审批完成 | 待实现 |
| M2-BE-09 | 超时自动撤销 | 截止时间、扫描、重启补扫及与人工操作互斥；不调用外部服务 | 待实现，时限待定 |
| M2-BE-11 | M2内部时段冲突控制 | 只检查M2已批准申请，防止同室重叠重复批准；提供查询与最终批准事务内互斥机制；撤销后不再计入有效冲突 | 待实现；已明确待审批不预占，最终批准的冲突控制后续落实 |

### 3.3 后续集成阶段待办

| 原编号 / 范围 | 内容 | 当前状态 |
| --- | --- | --- |
| M2-BE-10 | M1真实动态可用性、整室占用、按来源释放、失败重试/补偿/对账 | 暂缓；没有业务接口或适配器实现 |
| D1接入 | 用统一身份、组织和服务认证替换/接管独立阶段适配 | 暂缓；本地IdentityProvider已实现，替换方式见第6节 |
| D2接入 | 将M2本地教室标识和数据来源映射到统一空间主数据 | 暂缓；已实现RoomCatalog/LocalRoomCatalog，稳定本地教室ID及替换点见4.4节 |
| D3/D4接入 | 通知、操作审计服务调用及失败处理 | 暂缓；不据此阻塞M2核心业务 |
| M3相关 | 维修限制与申请/获批结果的冲突处置及多来源限制共存 | 暂缓，规则待集成阶段细化 |

仓库分工中黄浩洋的D2公共层职责仍需另行安排，但D2全量管理功能不作为本阶段M2独立闭环的前置条件，本次也没有开始实现D2。

### 3.4 当前完成顺序

按依赖实施，不按需求编号从小到大机械执行：

1. M2-BE-01：独立身份、申请资格与审批权限（已完成）。
2. M2-BE-02：本地教室与申请条件查询（已完成）。
3. M2-BE-06：多级审批流程与状态模型（已完成）。
4. M2-BE-03：提交申请（已完成，下一项为顺序5的查询功能）。
5. M2-BE-04：我的申请、详情与历史。
6. M2-BE-05：主动撤销，先交付待审批撤销。
7. M2-BE-07：审批待办、已办与记录查询。
8. M2-BE-11：M2内部时段冲突控制。
9. M2-BE-08：逐级通过与驳回，补齐真实已办记录及获批撤销的冲突解除验证。
10. M2-BE-09：超时自动撤销与重启补扫。

第1～3项建立独立基础，第4～6项交付申请闭环，第7～9项交付审批闭环，第10项完成自动处理并复验全链。流程模型先于提交；冲突互斥先于最终批准；截止字段及同步到期判断随模型/提交实现，最后才补自动扫描。第7项在决策功能交付前可真实返回空已办列表，不能伪造审批记录。

迁移、行为测试和本文件更新随每项完成；后续联动的稳定标识、状态迁移与实际入口也随开发记录。详细验收标准与待定规则见仓库[docs/m2/backend-plan.md](../../docs/m2/backend-plan.md)，该规划已按独立开发重写。

## 4. 给M2前端Agent：当前可调用接口

下表只记录源码已经存在的M2业务前缀接口；**表中列出的才是现有接口，尚无查询/决策/撤销接口**。

| 方法 | 路径 | 输入 | 成功响应data | 失败与权限 | 用途 |
| --- | --- | --- | --- | --- | --- |
| GET | `/api/m2/ping` | 无 | `{ "service": "m2-service", "version": "配置值" }` | 当前无认证要求 | 服务诊断 |
| GET | `/api/m2/integration-check` | 无 | M1完整响应包，见下例 | RestClientException时503；可不携带令牌 | 旧骨架网络诊断，M2业务页面不要依赖它 |
| POST | `/api/m2/auth/login` | JSON username、password | token、tokenType、expiresIn、expiresAt | 公开；400格式错误、401凭据错误/停用 | M2独立登录 |
| GET | `/api/m2/auth/me` | M2 Bearer | 可信用户及权限，见4.1 | 未登录/失效401 | 当前身份 |
| POST | `/api/m2/auth/logout` | M2 Bearer；不需要请求体 | null | 未登录/失效401 | 撤销当前会话 |
| GET | `/api/m2/eligibility` | M2 Bearer；不接收用户ID | 申请资格及审批基础范围，见4.1 | 未登录/失效401；无资格返回200+false | 资格展示 |
| GET | `/api/m2/rooms` | page、size、buildingCode、minCapacity、includeDisabled | items、total、page、size | M2认证；范围过滤；400参数错误 | 本地教室列表 |
| GET | `/api/m2/rooms/{roomId}` | 路径中的教室ID | room、openingWindows | M2认证；不存在/越范围统一404 | 本地教室详情 |
| GET | `/api/m2/application-options` | 无 | 当前时间/申请规则及检查范围 | M2认证 | 前端规则查询 |
| POST | `/api/m2/rooms/{roomId}/check-application` | 带偏移startTime、endTime、attendeeCount | eligible、violations及明确的未检查项目 | 申请权限；400/401/403/404；条件不符200+false | 无写入的条件预检 |
| GET | `/api/m2/rooms/{roomId}/approval-flow` | 教室ID | 版本化流程和顺序环节、指定审批人、超时配置 | 申请权限；未配置或不可用流程409 | 提交前流程预览 |
| POST | `/api/m2/applications` | Idempotency-Key头及申请JSON | 完整不可变提交回执 | 申请权限；201新建、200回放；400/401/403/404/409 | 创建待审批申请 |

成功响应外层为：

```json
{
  "code": "OK",
  "message": "success",
  "data": { "service": "m2-service", "version": "local" }
}
```

`version`由配置决定，`local`只是默认值。`integration-check`返回嵌套包，例如：

```json
{
  "code": "OK",
  "message": "success",
  "data": {
    "code": "OK",
    "message": "success",
    "data": { "service": "m1-service", "version": "local" }
  }
}
```

诊断调用依赖异常时返回HTTP503：`{"code":"DEPENDENCY_UNAVAILABLE","message":"依赖服务暂不可用","data":null}`。此映射不代表参数校验、权限拒绝等未来业务错误已经实现。

其他必要信息：

- 前端`request()`返回外层`data`，因此ping结果直接读取`service`；诊断接口解包后仍有一层M1响应。使用该封装提交JSON时需要`JSON.stringify`请求体。
- M2现在验证自身Bearer令牌，不接受platform登录令牌。建议M2前端独立保存`m2Token`并在M2请求中显式设置Authorization；不要覆盖其他模块的通用`token`。现有shared封装401时会删除通用token且只抛Error(message)，M2需使用模块自己的请求适配，按M2会话处理401并保留HTTP状态/业务code；本次未修改前端。
- `/actuator/health`、`/actuator/info`由配置暴露，但不是`/api/m2/`业务接口，当前前端Nginx没有对应代理，不作为M2页面依赖。
- 资格结果、申请DTO、初始状态和提交错误码已实现；申请列表分页、审批意见及实际操作接口尚未实现，见4.6～4.7节。前端不能把mock成功记录为真实联调通过。
- 独立阶段页面应明确“仅M2模块审批，尚未接入跨模块占用/维修校验”；不能因本地审批通过展示“全平台座位已占用”。后续真实字段确定后以接口返回结果驱动展示，不在前端自行推进审批或判断超时结果。

骨架基线为`e5edb282ae65c69dfcc6ffa6dd54ba8ffccf725f`；功能点1提交为`7e87192`；功能点2提交为`9157f1c`；本轮在`feat/m2-application-submission`实现顺序3、4，按用户最新授权提交到同名功能分支。具体提交及远端状态以Git记录为准。历史身份验证见第4.3节，最新提交/模型验证见第4.8节；实际审批操作未实现，依赖不可用的503分支仍未专项验证。

### 4.1 身份接口详细契约（已实现）

所有成功响应沿用`{code:"OK",message:"success",data:...}`，以下只展示data；身份响应设置Cache-Control: no-store。

**POST /api/m2/auth/login**：请求`{"username":"m2-applicant","password":"本机配置的密码"}`。用户名为1～64位字母/数字/下划线/点/连字符；密码非空，UTF-8最多72字节（避免BCrypt截断）。JSON缺失或格式错误返回400/INVALID_ARGUMENT；不存在的账号、错误密码、停用账号统一401/UNAUTHORIZED。登录时忽略旧Authorization，允许会话失效后重新登录。成功data：

```json
{
  "token": "本次生成的43字符不透明令牌",
  "tokenType": "Bearer",
  "expiresIn": 3600,
  "expiresAt": "2026-10-28T10:00:00Z"
}
```

expiresAt是服务端实际生成的UTC绝对时间，上例仅演示格式。默认3600秒，通过M2_SESSION_TTL_SECONDS配置，允许1～86400秒。

**GET /api/m2/auth/me**：携带`Authorization: Bearer <M2令牌>`。以申请演示账号为例：

```json
{
  "userId": "m2-local-applicant",
  "username": "m2-applicant",
  "displayName": "申请演示用户",
  "departmentId": "dept-software",
  "permissions": ["m2:application:apply"],
  "approvalDepartmentIds": []
}
```

不返回密码、密码摘要或会话摘要；客户端传入的userId、角色、院系或X-User-Id不会改变身份。每次请求从数据库核对账号是否启用及当前权限/范围，禁用账号或撤销权限/范围立即影响下一次请求。

**GET /api/m2/eligibility**：申请演示账号的data如下。查看此接口不需要申请权限，无权限时正常返回200并设置false，不能将它理解为业务提交成功。

```json
{
  "eligibleToApply": true,
  "ineligibilityReason": null,
  "departmentId": "dept-software",
  "canApprove": false,
  "approvalDepartmentIds": []
}
```

缺少申请权限时`eligibleToApply=false`、`ineligibilityReason="MISSING_APPLICATION_PERMISSION"`。canApprove需要`m2:approval:review`且至少有一个审批院系范围；不代表该用户可处理任意申请/当前审批环节。具体教室/时段/容量条件请调用第4.4节的check-application；申请状态和当前审批环节校验仍待后续功能实现。

**POST /api/m2/auth/logout**：需要有效M2令牌，无业务请求体；返回data=null，只撤销当前令牌，其他会话保留。被撤销/已过期令牌再调用返回401，不伪装成仍已登录。服务不使用Cookie、HTTP Basic或表单会话认证。

错误外层为`{code,message,data:null}`：400/INVALID_ARGUMENT、401/UNAUTHORIZED、403/FORBIDDEN。权限拒绝由后端M2Authorization执行；前端隐藏按钮不能替代它。功能点1的403曾通过测试源码策略探针验证；当前流程预览/提交已接入真实申请权限，实际审批操作API仍未交付。测试探针`/api/m2/_test/*`不部署到运行镜像。

### 4.2 本地账号、启动及后续复用方式

- 选择：M2自有账号+直接权限，不建立另一套公共层；申请权限为`m2:application:apply`，审批权限为`m2:approval:review`，审批范围是显式院系ID集合，不支持通配符。
- 后端基于scope允许审批人读取范围内申请，申请人读取本人记录；本人操作使用requireOwner。审批操作必须有权限、匹配资源所属院系并禁止自审。资源所属院系与ownerUserId必须从服务端记录读取，不能采用客户端传参。当前环节匹配已在纯状态模型中实现；后续实际审批服务仍需组合身份权限、指定审批人、当前环节、截止时间和数据库version条件，不能只靠模型或前端。
- 后续Service复用`security/M2Authorization`的currentUser、requireApplicant、requireOwner、requireReadable、requireApprover；身份来自SecurityContext，不信任请求中的用户声明。新`/api/m2/**`路由默认需要认证，诊断及登录白名单除外；每个资源操作仍要主动调用对应权限守卫。
- 密码采用带随机盐的BCrypt，工作因子12；会话令牌由SecureRandom生成32字节，只存SHA-256摘要。会话在数据库持久化，过期/退出后失效；登录会清理过期会话。
- V2结构迁移仅建表，不携带账号密码。LocalAccountSeeder只在`dev`且`M2_SEED_ENABLED=true`时运行；必须设置3个种子密码，每个至少12字符且UTF-8不超过72字节。再次启动不重置已有密码、权限或范围。

| 开发账号 | 稳定userId | 权限 | 审批范围 |
| --- | --- | --- | --- |
| m2-applicant | m2-local-applicant | m2:application:apply | 空 |
| m2-approver | m2-local-approver | m2:approval:review | dept-software |
| m2-viewer | m2-local-viewer | 空 | 空 |

三个基础账号归属dept-software；启用流程种子还会创建4.6节的终审账号。这些是明确标记的开发数据，不代表全组正式用户。没有写入源码的默认密码。本机随机密码保存在根目录被Git忽略、权限600的`.env`，变量名为M2_SEED_APPLICANT_PASSWORD、M2_SEED_APPROVER_PASSWORD、M2_SEED_VIEWER_PASSWORD。本机`.env.compose.local.yaml`已把这些值和种子开关传入M2。账号/权限管理页面、密码修改和找回不在本轮范围。

在仓库根目录，只启动MySQL和M2：

```sh
docker compose -f compose.yaml -f .env.compose.local.yaml up -d mysql m2
```

此命令不启动M1/M3/platform，但也不启动前端；8090代理访问需要已有前端服务。若需直接访问M2，可另建被忽略的`.env.m2-direct.yaml`，内容为`services: {m2: {ports: ["127.0.0.1:8083:8080"]}}`，在上述命令追加`-f .env.m2-direct.yaml`（放在up之前），然后直连8083。源码启动时使用Java21，并覆盖DB_URL为本机3307，Maven不会自动加载根目录.env。

后续统一认证接入时替换`IdentityProvider`的本地实现，并调整/停用独立登录入口；CurrentUser及M2Authorization作为业务层身份和权限边界保留。统一用户ID与m2-local-*需要显式映射，不能默认相等。不可让本地和远程IdentityProvider同时成为不明确的候选Bean。

### 4.3 功能点1验证记录（2026-10-28，历史记录）

- 本地容器全后端verify：24项通过，失败/错误/跳过均0；其中M2为18项（ping 1项、IdentitySecurityTest 17项）。测试实际经过Spring Security过滤链、JDBC会话及真实权限守卫，没有mock掉被测逻辑。
- 独立MySQL8测试库`campus_m2_auth_test`复跑相同M2测试：18项通过；空库应用V1/V2成功。测试库独立于业务库，测试清理不修改业务数据。
- 已有业务库`campus_m2`从V1升级到V2成功。新增4张身份表，未修改已应用V1。
- 隔离网络`campus-m2-identity-isolated`验证时只连接M2和MySQL；直接18083访问身份接口成功，无M1/M3/platform网络依赖。验证后已清理临时M2容器及隔离网络，8090的M2保持运行。
- 本机8090已更新M2容器并通过真实HTTP脚本：登录、可信身份、伪造userId忽略、申请资格、审批范围、退出、会话相互隔离。原有全栈smoke也再次通过，保留四服务、M2→M1诊断及platform开发登录兼容。
- 真实重启隔离M2容器后，重启前令牌仍可查询同一用户，退出后撤销生效，验证会话不依赖进程内存。
- 18项覆盖：错误/未知/停用账号、畸形JSON、缺少/伪造/过期令牌、身份伪造、本人数据、跨院系和空审批范围、禁止自审、权限/范围撤销即时生效、会话摘要保存、退出只撤销本会话、到期精确边界、重建Provider后仍可读取会话，以及种子校验/幂等。授权探针仅在测试源码，不是业务申请接口。
- 破坏验证：在临时源码副本移除M2Authorization的院系包含判断，执行approvalRequiresPermissionScopeAndDifferentOwner；测试失败，预期403实际200。原工作区源码未改动；正确版本的完整测试已通过。

通用验证命令（仓库根目录；需要Java21/Maven，默认测试用H2，无需启动外部业务服务）：

```sh
mvn -f backend/pom.xml -pl m2-service -am verify
python3 backend/m2-service/scripts/verify_identity.py --credentials-file .env
```

真实MySQL测试可设置M2_TEST_DB_URL、M2_TEST_DB_USER、M2_TEST_DB_PASSWORD再执行同一Maven命令；必须指向专用空测试库，测试会清理4张身份表。HTTP脚本可用`--base-url http://127.0.0.1:8083`测试直连，不输出密码或令牌。

功能点1交付时未修改前端、全组contracts或M1/M3/platform业务，当时未完成申请提交、流程或审批业务；当前进度见4.6～4.8节。接口的实际契约暂由本文件维护，后续跨模块Agent再统一对齐公共契约。

### 4.4 功能点2：教室及条件查询契约（已实现）

**GET /api/m2/rooms**：所有已认证M2用户可查询其可见教室。分页page从1开始、size默认20上限100；buildingCode为精确匹配的楼栋编码（1～64字符），minCapacity为1～10000整数，includeDisabled默认false。按buildingCode、roomNumber、id稳定排序，权限过滤在分页及total计算之前执行。未知筛选值返回空列表；非法参数返回400/INVALID_ARGUMENT。

- CAMPUS教室对全部已认证用户可见；DEPARTMENT教室对本院系用户及具有有效审批权限/范围的审批人可见。
- 审批范围只扩展查询，不授予跨院系申请权。申请预检还要求申请权限，并且教室为CAMPUS或归属本人院系。
- 不接受客户端userId/departmentId决定访问范围；不可见教室与不存在教室统一404/ROOM_NOT_FOUND。
- 停用教室默认不出现在列表；includeDisabled=true可查询范围内停用教室；详情会如实返回enabled=false。

列表data示例（items每项为Room对象）：

```json
{
  "items": [{"id":"m2-room-campus-101","name":"公共教室101","buildingCode":"M2-BUILDING-A","buildingName":"教学楼A","roomNumber":"101","capacity":40,"departmentId":"dept-software","accessScope":"CAMPUS","enabled":true}],
  "total": 1,
  "page": 1,
  "size": 20
}
```

**GET /api/m2/rooms/{roomId}**：data为`{room: Room对象, openingWindows:[...]}`。每个开放时段字段为dayOfWeek（1周一～7周日）、startMinute、endMinute（从本地当天00:00起算的分钟）。例如`{dayOfWeek:1,startMinute:480,endMinute:1320}`表示周一08:00～22:00。endMinute=1440表示次日00:00边界，不代表允许跨日持续使用。可有多个时段；缺少某日时段即该日不开放，相邻或重叠时段可合并覆盖，中间有空档不能跨越。当前没有节假日/临时闭馆日历，也不提供空间管理CRUD。

**GET /api/m2/application-options**：返回当前配置，前端读取这些值，不硬编码M1限制：

```json
{"timeZone":"Asia/Shanghai","intervalConvention":"[start,end)","timeStepMinutes":30,"minLeadMinutes":60,"maxDurationMinutes":480,"maxAdvanceDays":30,"allowCrossDay":false,"checkScope":"LOCAL_ROOM_RULES_ONLY","checksM2ReservationConflicts":false,"checksOtherModules":false}
```

初始值是本轮M2实现选择，不是任务书固定要求。对应环境变量：M2_ROOM_TIME_STEP_MINUTES、M2_ROOM_MIN_LEAD_MINUTES、M2_ROOM_MAX_DURATION_MINUTES、M2_ROOM_MAX_ADVANCE_DAYS。步长需为60的正整数因数；最长时长为步长整数倍、最多1440分钟；提前量0～525600分钟；提前天数1～365，非法配置启动即失败。最短提前量按服务端Instant计算，日期上限按Asia/Shanghai当天加N天，含上限当天。

**POST /api/m2/rooms/{roomId}/check-application**：无业务写入的预检，不是提交申请或资源锁。请求：

```json
{"startTime":"2026-11-02T09:00:00+08:00","endTime":"2026-11-02T11:00:00+08:00","attendeeCount":10}
```

起止时间必须带偏移，统一换算到Asia/Shanghai检查；结束晚于开始，人数为1～10000整数，小数人数和畸形/缺失参数400。无申请权限403；越范围404，具有审批查询范围但不是本人院系的DEPARTMENT申请403。合法请求的条件不满足返回200且eligible=false，不伪装成成功申请。结果data：

```json
{"roomId":"m2-room-campus-101","startTime":"2026-11-02T09:00:00+08:00","endTime":"2026-11-02T11:00:00+08:00","attendeeCount":10,"eligible":true,"violations":[],"checkScope":"LOCAL_ROOM_RULES_ONLY","notChecked":["M2_RESERVATION_CONFLICTS","M1_SEAT_RESERVATIONS","M3_REPAIRS"],"evaluatedAt":"2026-10-28T08:00:00Z"}
```

示例仅演示格式；测试使用可控Clock或动态未来日期。violations是`[{code,message}]`，可能同时出现多个原因：ROOM_DISABLED、CAPACITY_EXCEEDED、START_IN_PAST、INSUFFICIENT_LEAD_TIME、ADVANCE_WINDOW_EXCEEDED、DURATION_EXCEEDED、TIME_STEP_MISMATCH、CROSS_DAY_NOT_SUPPORTED、OUTSIDE_OPENING_HOURS。开始必须晚于当前时间；起止时间按30分钟等已配置粒度对齐（秒/纳秒为0）。不跨开放日，允许结束恰为次日00:00且被当天开放时段完整覆盖。预检通过仍未检查任何M2预约、M1座位、M3维修冲突。

**数据与复用入口**：V3的m2_room保存稳定ID、教室信息、院系、访问范围、启停用；m2_room_opening_window保存周开放时段。容量/日期/时段有数据库CHECK，楼栋+教室编号唯一，开放时段引用本库教室。LocalRoomSeeder独立于结构迁移，仅dev且M2_ROOMS_SEED_ENABLED=true时启用；已存在教室不会被覆盖或重置开放时段。

| 开发教室ID | 容量 | 范围/状态 | 开放时间 |
| --- | --- | --- | --- |
| m2-room-campus-101 | 40 | CAMPUS / 启用 | 每天08:00～22:00 |
| m2-room-software-201 | 24 | DEPARTMENT，dept-software / 启用 | 周一～周五09:00～18:00 |
| m2-room-disabled-301 | 80 | CAMPUS / 停用 | 配置每天08:00～22:00，但停用状态始终阻止通过预检 |

本机Compose覆盖已开启教室开发种子；源码默认不开启，不含正式校园空间数据。RoomCatalog是真实使用的静态教室边界，LocalRoomCatalog实现本库查询；后续D2替换时显式映射m2-room-*及楼栋ID。M2对本地教室无写入HTTP管理接口，不能把此处当作完整D2实现。

后续提交/最终审批业务调用`RoomService.requireEligible(roomId, CheckRequest)`重新核对静态条件；失败抛409及首个原因码。该方法已由ApplicationWriter在提交事务中调用，也通过测试专用守卫验证；尚无动态冲突锁，最终批准仍需M2-BE-11并发冲突控制。核心检查在RoomService.check，不能复制到Controller或信任客户端之前的eligible=true。RoomApplicationRules保存当前配置，提交时已保存规则及周开放时段快照；最终批准前仍需重验。

### 4.5 功能点2验证记录（2026-10-28）

- 新增RoomQueryTest 23项，无被测逻辑mock；覆盖认证/申请权限、分页前范围过滤、审批范围与申请权分离、禁用/容量、周日历空档、相邻重叠时段、起止边界、时间粒度/提前量/时长/日期上限、偏移归一化、跨日/00:00结束、小数人数/非法参数、参数化查询、数据库约束及开发种子幂等。
- 完整后端verify 47项通过；M2合计41项（原18+新增23），H2和真实MySQL测试库均通过。MySQL CHECK错误码3819与H2 SQLState 23513分别核对，未放宽实际约束。
- 业务库V2→V3升级成功；新建独立MySQL空库重放V1/V2/V3成功。V1/V2未修改，开发种子与结构迁移分离。
- 仅连接MySQL的隔离M2容器在18083通过真实HTTP；本机8090更新后，教室、身份验证脚本和原有全栈smoke均通过。
- 破坏验证：临时源码副本将“发现开放时间空档立即拒绝”改为跳过空档，对应测试失败，预期eligible=false实际true。工作区正确实现未修改；正确版本测试通过。

验证命令（仓库根目录）：

```sh
mvn -f backend/pom.xml -pl m2-service -am verify
python3 backend/m2-service/scripts/verify_rooms.py --credentials-file .env
python3 backend/m2-service/scripts/verify_identity.py --credentials-file .env
```

MySQL测试设置M2_TEST_DB_URL/USER/PASSWORD到专用测试库；测试会清理身份表以及m2_room、m2_room_opening_window，严禁指向业务库。HTTP教室脚本依赖明确的开发种子，使用动态未来日期，不输出密码或令牌，不创建申请。测试专用`/api/m2/_test/require-room/*`不在部署JAR中；没有业务提交假接口。

### 4.6 顺序功能点3：审批流程与状态模型

**GET /api/m2/rooms/{roomId}/approval-flow**：需要申请权限及教室申请范围，停用教室409。根据教室归属院系选取m2_approval_route当前指向的策略；策略按院系+version唯一，支持1～10个顺序环节，开发示例为两级。返回data：

```json
{"policyId":"m2-policy-software-v1","version":1,"name":"软件学院两级审批示例","departmentId":"dept-software","totalTimeoutMinutes":1440,"approvalCutoffMinutes":30,"steps":[{"stepNumber":1,"name":"院系初审","approverId":"m2-local-approver","approverName":"审批演示用户","timeoutMinutes":720},{"stepNumber":2,"name":"教室终审","approverId":"m2-local-final-approver","approverName":"终审演示用户","timeoutMinutes":720}]}
```

所有环节必须从1连续编号，指定不同审批人，人员存在且启用、具有m2:approval:review及教室院系范围，并且不是申请人。缺少/停用/院系不匹配的策略返回409/APPROVAL_POLICY_NOT_CONFIGURED；无环节、缺人、越范围、缺权限、自审或编号不连续返回409/APPROVAL_POLICY_INVALID，不自动通过。

本轮选择“具体人员的顺序审批”，不引入通用流程引擎或角色会签。策略调整应新增版本并切换route；提交时保存完整策略及审批人快照，后续配置变更不改写在途申请。人员权限在提交时验证，未来实际审批时还必须复验当前权限和指定人员身份。

申请状态枚举：PENDING_APPROVAL、APPROVED、REJECTED、CANCELLED、EXPIRED。环节状态：WAITING、PENDING、APPROVED、REJECTED、SKIPPED。初始仅第1级PENDING、其余WAITING；中间通过推进一级，最后一级通过才APPROVED；驳回终止并跳过后续；待审批撤销/超时跳过未完成环节。now>=有效deadline不能通过/驳回，早于deadline不能过期。纯模型当前不允许终态重开，也未定义已批准撤销规则。

`ApprovalStateMachine`只提供被测试的纯状态迁移，**没有实际通过/驳回/撤销/定时任务API**。后续决策服务需要读DB当前状态，组合M2Authorization、快照指定人员、当前环节、有效截止时间、version条件和事务写入；不能只调用模型就声称审批业务完成。

开发样例：保留原m2-approver作为第1级；新增m2-final-approver，userId=m2-local-final-approver，dept-software，只有审批权限及该院系范围。LocalWorkflowSeeder仅dev且M2_WORKFLOW_SEED_ENABLED=true时启用，依赖基础账号种子先运行；另需M2_WORKFLOW_FINAL_APPROVER_PASSWORD（12字符以上且UTF-8最多72字节）。本机随机值只在被忽略的.env，未进入源码。三个种子执行顺序为账号10、教室20、流程30；重复运行不重置人员密码、策略内容或已有route选择。

### 4.7 顺序功能点4：提交申请

**POST /api/m2/applications**：必须携带M2 Bearer与`Idempotency-Key`。键为1～128位字母/数字/点/下划线/冒号/连字符，区分大小写，按当前用户隔离；数据库只保存键的SHA-256摘要。请求：

```json
{"roomId":"m2-room-campus-101","startTime":"2026-11-02T09:00:00+08:00","endTime":"2026-11-02T11:00:00+08:00","attendeeCount":10,"purpose":"软件工程课程项目讨论"}
```

用途去除首尾空白后1～1000个Unicode字符；起止时间必须带偏移且结束晚于开始；人数为1～10000整数。客户端的applicantId、status、currentStep等声明不会决定身份或状态。服务端复用RoomService.requireEligible，重新验证启停用、容量、时段、开放时间和申请范围；预检成功不能代替提交校验。待审批申请不预占教室，同室重叠申请可同时待审批，真正的M2最终批准冲突及M1/M3限制仍未实现。

首次创建HTTP201，外层code=OK；同用户同键同内容重试HTTP200。两者data是同一不可变提交回执，Idempotency-Replayed头分别为false/true，Cache-Control为no-store。data字段：

| 字段 | 含义 |
| --- | --- |
| applicationId | m2-app-加UUID的稳定申请ID |
| applicantId/applicantName/applicantDepartmentId | 可信申请人快照 |
| room/openingWindows/rules | 教室、周开放时段和本次规则完整快照，字段沿用功能点2 |
| startTime/endTime/attendeeCount/purpose | 标准化后的申请信息；时间输出UTC ISO8601（Z） |
| status/currentStep/version | 初始PENDING_APPROVAL、第1级、版本0 |
| createdAt/approvalDeadline | 服务端UTC创建时间及总审批截止时间 |
| policy | 完整流程版本/环节配置快照，格式见4.6节 |
| stages | 每级stepNumber/name/approverId/approverName/timeoutMinutes/status/deadline；初始PENDING、WAITING… |

总审批截止为min(创建时间+totalTimeoutMinutes，开始时间-approvalCutoffMinutes)，必须严格晚于创建时间；首级截止为min(创建时间+首级timeoutMinutes，总截止)，后续级deadline为null，留待实际激活时计算。后续决策及超时扫描必须使用当前环节deadline与总deadline的较早者，不能只看总截止。开发示例为总1440分钟、每级720分钟、开始前30分钟截止，这些是本地策略值，不是任务书规定。deadline已持久化，自动超时扫描仍待顺序10实现。

幂等请求摘要以教室ID、起止Instant、人数和去除首尾空白的用途计算；等价时间偏移可安全回放。同键不同内容409/IDEMPOTENCY_KEY_REUSED；校验失败或事务回滚不占用键。首次响应丢失时，前端应保留原键与请求重试，不能直接另造键；编辑成另一份申请再使用新键。当前没有GET申请详情接口，回放可找回原提交结果。

**回执不是实时申请详情**：submission_snapshot永不作为后续审批状态覆盖目标；同键重试返回原创建回执，即使时间、教室、流程或人员配置已经改变。后续功能点5需要将实时行状态与不可变元数据快照组合查询，不能把回执中的PENDING_APPROVAL当成当前状态。

状态码：400/INVALID_ARGUMENT（参数/键/JSON错误）、401/UNAUTHORIZED、403/FORBIDDEN、404/ROOM_NOT_FOUND；409还包括教室条件原因码、APPROVAL_POLICY_NOT_CONFIGURED、APPROVAL_POLICY_INVALID、NO_APPROVAL_WINDOW和IDEMPOTENCY_KEY_REUSED。500等非业务错误时保留原键以核实结果，不在前端推断创建失败。

**持久化与后续接入**：V4新增m2_approval_policy、m2_approval_policy_step、m2_approval_route、m2_application、m2_application_stage。申请DATETIME(6)显式以UTC LocalDateTime存取，createdAt截断到微秒；JSON时间为Instant。申请人/教室/策略标识是逻辑引用并保留快照，便于后续D1/D2替换及保留历史；环节与申请、策略环节与策略有本库外键。应用及环节version初始0，未来操作必须条件更新，当前尚无实际决策并发控制。

提交链路：ApplicationSubmissionService（鉴权、规范化、幂等协调）→ApplicationWriter.create（Spring事务）→RoomService/ApprovalPolicyService复验→ApplicationStore.insert（申请和所有环节）。同用户键摘要唯一；重复插入失败后，writer事务先回滚，协调器再读取获胜回执，避免在失败事务中继续查询。模型迁移、最终占用、通知/审计调用未接入，不要在Controller复制业务逻辑。

### 4.8 功能点3、4验证记录（2026-10-28）

- 新增ApprovalStateMachineTest 8项和ApplicationSubmissionTest 23项：顺序流转、驳回/撤销/到期模型、越级/重复/终态拒绝、权限与身份伪造、无/坏策略、人员启停用/权限/范围/自审、截止时间、快照版本隔离、用途和整数人数、时区等价、用户隔离及键大小写、幂等回放。
- 完整后端78项通过；M2在H2与真实MySQL各72项通过。6个并发同键请求只有1次201、其余200，同一申请ID，库内1条申请和2条环节。
- 通过专用测试库的临时CHECK约束令第2级保存失败，验证申请、首级环节和幂等键都回滚；解除故障后原键可成功创建。没有mock事务或持久化核心逻辑。
- MySQL业务库V3→V4升级成功，独立空测试库重放V1～V4通过；已有V1～V3未修改，结构不含业务种子。
- 隔离网络仅M2+MySQL完成流程预览、真实提交、回放、冲突和权限HTTP验证；8090环境完成相同检查并回归身份/教室与原smoke。
- 破坏验证：临时源码副本取消请求摘要比较，同键不同内容从409变成200，对应测试失败；工作区正确实现未修改。

运行`mvn -f backend/pom.xml -pl m2-service -am verify`复验M2；真实MySQL通过M2_TEST_DB_URL/USER/PASSWORD指向专用测试库。本轮测试会清理申请/环节、策略/route、教室和身份数据，绝不能使用业务库。

`python3 backend/m2-service/scripts/verify_submission.py --credentials-file .env`会创建1条用途标注为“[M2开发验证]”的真实本地开发申请，并验证回放；可用--base-url直连隔离容器。脚本不输出密码/令牌，不批准或取消申请，不能用于生产地址。验证产生的开发申请保留用于后续展示，不代表真实校园预约。

## 5. 给M2前端Agent：业务接口交接台账

以下为待交付的能力清单，**路径/字段待实现时逐项填写**，避免把旧规划中的建议URL当成已发布契约。

| 能力 | 当前状态 | 正式方法/路径、请求/响应、权限、示例、验收 |
| --- | --- | --- |
| 独立登录/当前身份/退出 | 已验证 | POST `/api/m2/auth/login`、GET `/api/m2/auth/me`、POST `/api/m2/auth/logout`；详见第4.1节 |
| 申请资格/审批基础范围 | 已验证 | GET `/api/m2/eligibility`；返回本人申请权限及审批院系范围；尚不判断具体教室资格 |
| 教室列表、详情、申请规则与条件校验 | 已验证 | GET `/api/m2/rooms`、`/rooms/{roomId}`、`/application-options`；POST `/rooms/{roomId}/check-application`；详见4.4节 |
| M2内部时段冲突查询 | 未实现 | 待填写；说明只覆盖M2已批准申请，查询结果不能替代最终批准时的互斥检查 |
| 流程预览 | 已验证 | GET `/api/m2/rooms/{roomId}/approval-flow`，申请权限，见4.6节 |
| 提交申请 | 已验证 | POST `/api/m2/applications`，Idempotency-Key必填，201新建/200回放/409冲突，见4.7节 |
| 我的申请、详情和历史 | 未实现 | 待填写；必须说明状态枚举、分页和数据可见范围 |
| 主动撤销 | 未实现 | 待填写；必须说明可撤销状态、截止和重复撤销结果 |
| 审批待办、已办及记录 | 未实现 | 待填写；必须说明当前环节和权限范围 |
| 通过/驳回 | 未实现 | 待填写；必须说明意见要求、版本冲突和重复操作结果 |
| 超时结果查询 | 未实现 | 待填写；是否复用申请详情由实现决定 |

每个接口实现后，必须在此补充真实方法/路径、参数必填及限制、状态/字段含义、请求和响应示例、认证方式、HTTP状态及业务错误码、实现与测试位置、最近验证结果。不只写“已完成”。破坏性变化要记录旧行为、新行为及前端需要调整的地方。

## 6. 给跨模块联动Agent：独立开发期间要留下什么

下表持续登记实际进展。当前M2有身份、教室以及V4的流程/申请/环节表；尚无业务事件投递、占用适配器或联动任务。

| 必须留存的信息 | 后续M2开发时记录内容 | 当前情况 |
| --- | --- | --- |
| 稳定业务标识 | 申请ID的类型/生成方式、用户及教室ID来源、是否可变；本地教室与统一D2的映射方案 | userId为服务端本库VARCHAR(64)主键；开发账号使用m2-local-*；院系为dept-software；本地教室ID为m2-room-*；申请ID为m2-app-加UUID，全局稳定不复用 |
| 数据与迁移 | 每张表、字段、索引/约束、Flyway版本、种子入口，哪些是开发数据 | V2身份、V3教室、V4流程3表/申请2表；LocalAccountSeeder/LocalRoomSeeder/LocalWorkflowSeeder独立种子默认关闭 |
| 时间约定 | 带偏移ISO8601、Asia/Shanghai业务日历、[start,end)；存储及截止判定 | 申请DATETIME(6)显式存UTC LocalDateTime，回执使用UTC Instant；createdAt截断到微秒；到期边界now>=deadline不可决策；自动扫描仍未实现 |
| 业务状态机 | 实际枚举、合法迁移、最终通过/驳回/撤销/超时的入口方法 | ApprovalStateMachine为纯模型，已定义PENDING_APPROVAL/APPROVED/REJECTED/CANCELLED/EXPIRED；无实际决策API或DB迁移执行服务 |
| 可用性计算 | M2内部冲突如何判断、哪些限制未纳入；本地教室数据从哪里读取/替换 | RoomService.check判断本地静态条件，requireEligible供后续写操作复验；未检查任何预约/维修冲突；RoomCatalog可替换 |
| 业务变化接入点 | 最终审批通过、驳回、主动撤销、超时撤销时的实际服务方法；记录谁、何时、为什么改变状态 | 提交入口ApplicationSubmissionService→ApplicationWriter事务；纯模型ApprovalStateMachine；最终通过/驳回/撤销/超时的持久化服务尚无实现 |
| 外部能力替换位置 | 身份解析、空间查询、可用性/占用/释放等边界的实际类/接口；区分本地实现与真实远程实现 | security/IdentityProvider.authenticate是身份边界；LocalIdentityService是本地实现；CurrentUser是可信用户模型；教室边界为room/RoomCatalog，实际实现LocalRoomCatalog；占用/释放边界尚无实现 |
| 重复和并发行为 | 创建/决策/撤销幂等、审批与超时竞争、版本冲突规则 | 同用户键SHA-256唯一约束，校验请求摘要，事务失败后读获胜回执；六线程只建一单；决策/撤销并发控制仍待实现 |
| 验证与已知限制 | 单元/数据库测试入口、代表场景、真实/模拟边界、明确未覆盖的故障情况 | M2共72项、全后端78项通过，见第4.8节；尚无实际审批操作和查询/撤销/超时链路 |

后续集成必须注意：

1. M2只维护自身申请/审批，M1负责动态座位占用；禁止直接修改M1/M3数据库或调用其内部类。
2. 独立阶段“审批通过”与集成阶段“跨模块资源已确认”是不同事实。接入时需要独立的资源同步状态或等效机制，调整前端契约，不能把旧的APPROVED直接视为已经占用。
3. 集成来源至少能表达M2、申请ID、教室ID、起止时段；同一来源的释放不能解除M3维修或其他申请限制。最终字段与接口由集成Agent结合三个模块真实实现确定。
4. 必须处理最终通过与已有个人预约冲突、占用超时但实际成功、撤销时迟到占用、多个限制并存、重试/重启恢复等情形。这些是集成阶段工作，不将本地通过测试当成证据。
5. 既有`integration-check`只是ping。它可以保留作诊断，不能用它代替真实业务占用验收，也不能让前端用它决定是否可审批。
6. 独立开发产生的已通过/未来时段申请，接入时是否补占用、如何处理冲突和本地教室ID迁移，必须有明确切换策略；不能批量默认已同步，也不能悄悄改写历史结果。
7. 任务书的最终验收要求包括M2审批后全室座位受限、驳回/超时撤销后的回滚以及来源可追溯。独立阶段只能验收M2本身，尚不满足这条跨模块链路。

## 7. 本文更新规则

后续每次改变功能、接口、状态机、迁移、配置或外部边界时，同步更新本文相关表格和日期，保留需求编号以及实现/测试位置。

- 状态明确使用：未实现 / 实现中 / 已实现未验证 / 已验证 / 暂缓。代码存在不等于验证通过；以实际执行结果登记。
- 本地替身或开发数据必须注明启用配置、覆盖范围、局限与真实实现替换位置，不让调用方误认为已接通外部模块。
- 开发方案中的候选字段/状态与正式接口分开；正式契约以实际代码和验证结果为据。如果文档与代码不符，先核对并修正文档，不能猜测。
- 每轮交接说明新增/变更接口、前端影响、尚未实现项、留给集成Agent的入口与风险；不把暂缓项从清单删掉。
- 不记录密钥、真实用户隐私或生产数据；不代签其他成员确认。

### 变更记录

| 日期 | 变更 | 代码/验证影响 |
| --- | --- | --- |
| 2026-10-28 | 建立M2前端/集成双读者交接文档；按用户要求改为独立开发、后续另做联动；登记现有骨架与全部业务待办 | 本次仅文档；没有新增接口、表、状态机或适配器 |
| 2026-10-28 | 调整10项功能及完成顺序：原M2-BE-10暂缓，新增M2-BE-11内部冲突控制；重写独立实施规划，原全量方案归档 | 当时全部业务待实现 |
| 2026-10-28 | 完成M2-BE-01独立身份与权限，新增4个身份/资格接口、V2迁移、可选开发种子及行为验证 | 全后端24项、M2在H2与MySQL各18项通过；隔离网络和8090 HTTP通过；权限破坏验证有效；其余9项待实现 |
| 2026-10-28 | 完成M2-BE-02本地教室与申请条件查询，新增4个接口、V3迁移、可选教室种子及23项测试 | 后端47项、M2在H2/MySQL各41项；真实HTTP、迁移和空档破坏验证通过；其余8项待实现 |
| 2026-10-28 | 完成顺序3/4：版本化审批模型、流程预览和事务提交，新增V4及幂等提交回执 | 后端78项、M2在H2/MySQL各72项；并发/回滚/快照、真实HTTP及破坏验证通过；实现完成时保留本地，后续按用户授权提交推送 |
