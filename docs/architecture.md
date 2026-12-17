# 校园资源服务平台架构设计说明书

## 1. 设计目标与约束

[需求规格说明书](requirements.md)定义业务结果。本文说明这些结果由哪个服务判定、保存在何处，以及跨服务调用中断后如何恢复。核心约束是**一间教室只有一个地方可以决定座位能否分配**。申请、维修和个人预约各自有生命周期，座位服务统一处理它们对空间的影响。

| 设计目标 | 实现策略 | 验证依据 |
| --- | --- | --- |
| 个人预约与整室占用互斥 | M1 统一锁定对应教室的数据行，写入前复查所有限制 | M1-02、INT-01 的并发与相邻时段场景 |
| 每项限制有独立来源 | 用申请号或工单标识登记、解除，查询时合成 | INT-02、INT-03 的双工单和已批整室场景 |
| 区分业务拒绝与回包丢失 | 先保存操作，再调用下游，按原标识重试或复核 | M2-03、M3-03 的恢复场景 |
| 跨服务保持授权与追溯一致 | 共享会话、有效权限视图、审计和邮件出箱 | D-01 至 D-03 的越权、重放和查询场景 |
| 可重复部署与回退 | 有序迁移、分服务授权、同一制品经测试后批准发布 | REL-01 至 REL-03 的环境与版本检查 |

## 2. 系统上下文与运行单元

学生、教职工、管理员和物业人员通过同一个 Web 应用操作。教室屏幕使用管理员授权的签到码展示页。浏览器仅访问同源网关，生产入口由主机 Nginx 终止 HTTPS。图中实线表示请求或邮件投递，虚线表示数据库访问。

```mermaid
flowchart TB
    Users["用户浏览器与教室屏幕"] --> Web["Web 网关 · Nginx 与 Vue"]
    subgraph Services["应用网络"]
        P["platform · 身份与公共服务"]
        S["seat · M1 座位与空间"]
        A["approval · M2 教室审批"]
        R["repair · M3 物业工单"]
    end
    Web --> P
    Web --> S
    Web --> A
    Web --> R
    A -->|目录与整室占用| S
    R -->|目录与维修限制| S
    R -->|受影响的申请清单| A
    P --> SMTP["SMTP 邮件服务"]
    P -.-> DB[("PostgreSQL")]
    S -.-> DB
    A -.-> DB
    R -.-> DB
```

前端使用 Vue 3、TypeScript 和 Vite。后端使用 Java 21、Spring Boot 3、Spring JDBC 和 Maven。四个常驻服务各有可执行 JAR、容器、健康检查和数据库账号。每个环境共用一个 PostgreSQL 16 实例。业务服务独立运行，版本验收与生产切换以整套系统为单位。

| 单元与代码入口 | 负责的决定 | 依赖和边界 |
| --- | --- | --- |
| [Web](../frontend/src/App.vue) | 依权限显示导航、组合本人记录、呈现操作结果 | [API 客户端](../frontend/src/api.ts)负责同源请求。搜索结果和可操作按钮仅是当前快照 |
| [M1 座位服务](../backend/seat-service/src/main/java/edu/campus/seat) | 目录、座位分配、签到与超时、整室占用、维修封锁、来源统计 | 空间规则的唯一写入方。处理占用时无需回调审批或物业 |
| [M2 审批服务](../backend/approval-service/src/main/java/edu/campus/approval) | 申请快照、两级决定、到期撤销、终审结果确认、整室维修通知 | 读 M1 目录，向 M1 申请占用，接收 M3 的受影响申请清单 |
| [M3 物业服务](../backend/repair-service/src/main/java/edu/campus/repair) | 派工、履约、时限、验收、评价、跨服务命令 | 向 M1 核实封锁与解除，向 M2 转交受影响清单 |
| [平台服务](../backend/platform-service/src/main/java/edu/campus) | 登录入口、角色授权、审计查询、邮件投递 | 读取必要的空间和单号数据，管理平台授权与投递 |
| [公共库](../backend/common/src/main/java/edu/campus) | 共享权限判断、会话安全、时钟、审计追加、通知登记、内部契约与客户端 | 编译到服务进程中，各业务服务在本地事务内调用 |
| [数据库初始化](../backend/bootstrap) | 运行 Flyway、按环境初始化种子 | 一次性运行。随后由 `provision` 单独建立运行账号及授权 |

[Compose 清单](../compose.yaml)描述进程依赖。[网关配置](../deploy/web.conf)按路径选择上游，`/health` 指向平台服务就绪探针。定位局部故障时还须逐一查看业务容器状态。

## 3. 关键架构决策

### ADR-01 公共能力 D 的分工与治理

**决定**　按公共能力的业务依赖划分维护责任，每项契约有明确提供方。运行时集中办理登录、授权维护、审计读取和发信，业务进程复用同一套权限、审计及通知代码。

| 考虑的组织方式 | 工作量与契约代价 | 故障定位 |
| --- | --- | --- |
| 全部公共能力由一个组维护 | 对外入口集中，空间、身份、投递三条需求线同时依赖该组排期 | 单组先接收所有故障，再分辨业务和基础设施问题 |
| 各业务组各自实现 | 各组可独立改动，同一授权、地址和通知规则需要多次实现与对齐 | 相同资源可能产生多套判断，排查需逐一比对 |
| 按子域确定维护方，三个组共同使用（采用） | 复用已有业务知识，分摊公共任务，跨组变化需核对调用方兼容性 | 从决策数据、接口回执和投递记录直接找到责任边界 |

| 公共子域 | 维护职责 | 故障交接点 |
| --- | --- | --- |
| 空间与座位 · M1 | wanjiu09 负责主数据和可用性，ysh225 负责空间管理与运营界面 | 目录与实际占用由 M1 核查，发起方提供场地、单号、时段和操作号 |
| 身份与权限 · M2 | Dr-WTF-C 负责身份权限模型，Shiye0519 负责授权界面与交付流水线 | 有效权限和范围解析由身份维护方核查，各域核查资源归属、审批次序及回避规则 |
| 审计与通知 · M3 | wangxiaoming798 负责审计，tj12323 负责通知投递 | 业务方核对触发时点、收件人及事件键，公共维护方核查审计写入、出箱和 SMTP 结果 |

**共同约定与依据**　以三项跨组用例确认边界。终审与个人抢座必须由同一方判断冲突，撤权须对原会话后续操作生效，维修开工后即使邮件延迟也须维持封锁。这些约束分别落在空间服务、有效权限视图和事务出箱。需求与架构基线可追溯至 `b1d30d1`，服务拆分见 `e0c38e0`。

变更时由提供方列出路径、权限、字段、错误语义和现存数据影响。消费方核对旧请求、在途命令和恢复用例。双方按[合并请求模板](../.github/pull_request_template.md)记录影响、验证与尚待解决的分歧，评审结论以实际评审记录为准。接口职责与验收条件同步维护。

### ADR-02 服务独立运行，共享数据库实例

服务拆分使审批、维修和座位任务可分别启动、检查和恢复。选用同一实例便于维护公共会话、统一迁移及本地事务出箱，代价是数据库故障可能同时影响全部服务，结构变更也需要协调发布。用角色授权约束业务表写入，通过内部 HTTP 跨域协作。每个环境独立配置数据库卷、网络和凭据。

### ADR-03 以来源记录表示可用性

单一“空闲/占用”字段无法区分两张维修工单和一张整室批准各自的有效期。M1 分开保存三类来源，写操作按教室串行裁决，查询时按时段合成。整室只登记一行，室内座位随教室受限。同室热门时段的并发写入可能排队，换来清晰的冲突次序和按来源恢复能力。

## 4. 数据模型与事务边界

各服务通过教室、座位和业务单据的稳定标识关联数据。表结构、外键及索引的变更记录见 [Flyway 迁移脚本](../backend/bootstrap/src/main/resources/db/migration)。

### 4.1 数据所有权

| 写入主体 | 核心表与键 | 约束与用途 |
| --- | --- | --- |
| `campus_seat` | `seat_building`、`seat_room`、`seat_catalog`、`seat_settings` | 楼名、楼层、房号定位空间，座位标签在教室内唯一。开放日按周一至周日编码，停用和注销保留历史引用 |
| `campus_seat` | `seat_reservation`、`seat_room_code` | 预约含座位、用户、起止及创建时间。按座位和时段查冲突，按用户和创建时间查历史。签到码以教室和日期为主键 |
| `campus_seat` | `seat_room_hold`、`seat_hold_attempt`、`seat_cancelled_source` | 申请 ID 标识占用，尝试 ID 标识单次终审结果。已解除的来源保留标记，拦截迟到指令 |
| `campus_seat` | `seat_repair_block`、`seat_repair_affected_application` | 工单 ID 标识封锁，保留建立、解除时刻与首次受影响的申请集合 |
| `campus_approval` | `room_application`、`room_application_step` | 申请保留提交时的场地快照、用途、期限、状态和在途终审信息，步骤按序追加 |
| `campus_repair` | `repair_order`、`repair_step`、`repair_escalation`、`repair_command` | 工单保存当前责任人、阶段、周期、期限及验收信息。升级按工单与周期去重，命令按工单与操作区分 |
| `campus_platform` | `access_role`、`access_role_permission`、`access_grant`、`notification_contact` | 维护角色、权限、授权范围和邮件联系信息，结合 `identity_account` 得到有效身份 |
| 公共设施 | `spring_session`、`spring_session_attributes`、`audit_event`、`notification_outbox` | 各服务共享会话，业务事务可追加审计与待发邮件，平台读取审计并更新投递结果 |

[服务授权脚本](../deploy/service-grants.sql)按表前缀授权并单列公共权限。业务进程读取 `identity_effective_permission` 和必要账号列。平台额外只读访问 `seat_room`、`seat_catalog`、`campus_business_reference` 和审计表，用于授权目录和业务单号解析。增加表时须同时核对表名前缀、序列和所需授权。

### 4.2 标识、时间与读模型

- 教室、座位使用稳定目录 ID。三类业务单据用 UUID 作为内部标识，持久化序号派生 ZW、JS、BX 业务单号。外部显示、跨域通知及审计检索可沿用同一单号。
- 接口接受业务日期和整数小时。服务按 `Asia/Shanghai` 换算为时间点，以 `timestamptz` 保存关键时刻。业务规则使用 [CampusClock](../backend/common/src/main/java/edu/campus/time/CampusClock.java)，本地配置可固定演示时间。命令租约和投递重试使用数据库时间，演示时钟暂停期间仍可恢复通信。
- M2 本人申请可使用提交时的快照，终审仍查当前目录。M3 保存报修时地点，列表在目录可用时显示当前地址。M1 运营来源查询按指定座位和日期合并预约、整室占用与维修封锁，每个来源返回当前动作和变化时间。完整操作顺序由审批步骤、维修步骤与审计补足。

### 4.3 本地提交原则

业务模块在自己的事务中更新业务行，并按事件需要写入步骤、审计及通知出箱。M2 和 M3 先提交待执行的跨服务写操作，再发起 HTTP 调用，最后在新事务中核对原操作并保存结果。调用方与 M1 之间存在短暂的确认期。期间资源能否预订由 M1 已提交的数据决定，调用方保留待确认提示。

## 5. 接口与安全设计

### 5.1 浏览器接口

以下路径相对 `/api`，共享测试站由前端使用 `/test/api` 前缀。日期格式为 `YYYY-MM-DD`，起止小时为整数。路径中的 `{id}` 指向实际资源标识，展示单号随业务对象返回。登录使用表单，业务提交使用 JSON。

| 业务 | 方法与路径 | 关键字段或返回值 |
| --- | --- | --- |
| 身份 | `GET /csrf`、`POST /login`、`GET /me`、`POST /logout` | 获取防伪请求头名与令牌，登录后由会话识别当前用户 |
| 授权与审计 | `GET /access/catalog`、`POST /access/roles`、`POST /access/grants`、`DELETE /access/grants/{id}`、`GET /audit` | 角色、权限、授权范围，审计可按 `type`、`id` 筛选 |
| 教室与查座 | `GET /rooms`、`GET /rooms/time`、`GET /seats` | 校园时间与预约上限。查座必填 `date`、`startHour`、`endHour`，可选 `building`、`roomId`、`outlet` |
| 预约与签到 | `POST /reservations`、`GET /reservations`、`POST /reservations/{id}/check-in` | 提交 `seatId` 和时段，返回 `reference`、`status`、`checkInDeadline` 等。签到提交 `code` |
| 资源管理 | `/manage/rooms`、`/manage/rooms/{roomId}/seats`、`/manage/seat-settings` | 教室、座位集合支持 GET 和 POST，单项支持 PUT 和 DELETE。设置支持 GET 和 PUT |
| 展示与运营 | `GET /rooms/{roomId}/check-in-code`、`GET /operations/seat-stats`、`GET /operations/rooms/{roomId}/seats`、`GET /operations/seat-sources` | 展示码响应禁止缓存。统计按日期及可选教室，来源按 `seatId`、`date` |
| 教室申请 | `GET /room-applications/rooms`、`GET /room-applications`、`POST /room-applications` | 目录含开放信息。`mine=true` 查询本人记录，创建提交 `roomId`、日期、起止小时和 `purpose` |
| 两级审批 | `POST /room-applications/{id}/decisions` | `decision` 取 `APPROVE` 或 `REJECT`，`reason` 为说明。当前环节由服务端判断 |
| 报修与派工 | `GET /repairs/rooms`、`GET /repairs`、`POST /repairs`、`GET /repairs/{id}/technicians`、`POST /repairs/{id}/assign` | 新建提交 `roomId`、`description`，派单提交 `technician` |
| 履约与核验 | `POST /repairs/{id}/` 后接 `start`、`complete`、`return`、`accept`、`rate` 或 `commands/{operation}/review` | 完工及退回提交 `note`，验收与评价按身份提交 `rating`、`note`，核验针对指定命令 |

三个主业务的创建成功返回 201。常见拒绝为 400 参数错误、401 会话失效、403 缺少权限、404 目标缺失或超出可见范围、409 状态或资源冲突。终审和维修写操作遇到 503 时可能已经受理，客户端应先刷新原单。维修命令异常还返回 `code`、`operation`、`status`、`retryable`、`needsReview` 和 `nextRetryAt`，用于区分自动重试与人工核验。

### 5.2 认证与授权

[IdentitySecurity](../backend/common/src/main/java/edu/campus/identity/IdentitySecurity.java)使用 BCrypt 校验密码。Spring Session JDBC 使网关路由到不同服务后仍能识别同一登录会话。前端在修改请求前获取 CSRF 令牌并按返回的头名发送。业务服务从 Principal 取得账号，提交人、审批人和维修操作者由服务端确定。

[AccessRules](../backend/common/src/main/java/edu/campus/identity/AccessRules.java)依据有效权限视图形成请求内快照。`ALL`、`DEPARTMENT`、`ROOM` 分别覆盖全校、院系、教室。权限授予决定可操作的资源集合，业务层再执行院系开放、本人记录、审批回避、当前指派人等检查。`AUTH_MANAGE`、`SETTINGS_MANAGE`、`AUDIT_READ` 要求全校范围。

### 5.3 内部 HTTP 契约

[公共契约](../backend/common/src/main/java/edu/campus/contract)由 [SeatClient](../backend/common/src/main/java/edu/campus/client/seat/SeatClient.java) 和 [HttpApprovalNotices](../backend/common/src/main/java/edu/campus/client/approval/HttpApprovalNotices.java) 调用。网关对 `/internal/` 和 `/actuator/` 返回 404。内部请求采用无状态认证，`X-Campus-Service-Token` 由环境注入。该凭据建立环境内服务间信任，用户授权检查由发起业务的服务执行。

下表的 `R` 代表 `/internal/seat/rooms`。`{room}` 是教室 ID，`{id}` 在占用路径指申请 UUID，在维修路径指工单 UUID。

| 调用方向 | 方法与路径 | 输入、返回与重放约定 |
| --- | --- | --- |
| M2、M3 → M1 | `GET R`、`GET R/{room}` | 目录和单室信息包含地址、开放日、起止小时、院系及启用状态。历史场地可回查，各调用方筛选可选项 |
| M2 → M1 | `PUT R/{room}/holds/{id}` | `start`、`end`、`applicantDepartment`、`reference`、`deadline`、`attemptId`。成功 204，业务冲突 409。同次尝试核对载荷后重放 |
| 占用解除契约 | `DELETE R/{room}/holds/{id}` | 按申请标识登记解除并阻止迟到的建立请求，返回 204。常规待审驳回与到期尚无占用，可在 M2 本地结束 |
| M3 → M1 | `PUT R/{room}/repairs/{id}` | 提交 `actor`、`reference`，返回首次封锁时受影响的申请 UUID 数组，重放沿用该快照 |
| M3 → M1 | `PUT R/{room}/repairs/{id}/release` | 提交 `actor`，只解除该工单的封锁，返回 204 |
| M3 → M1 | `GET R/{room}/repairs/{id}/receipt` | 读取实际封锁教室、是否存在、起止时刻、关联申请及防止重新封锁的标记 |
| M3 → M2 | `PUT /internal/approval/repair-notices/{ticket}` | 提交教室、工单短单号、院系和申请 ID 清单。按工单、申请、接收人去重入箱，成功 204 |

[InternalHttp](../backend/common/src/main/java/edu/campus/transport/InternalHttp.java)设置连接超时 2 秒、读取超时 6 秒。远端错误保留 HTTP 状态和可解析的业务错误码。连接中断意味着结果有待确认，恢复策略由命令所属业务决定。

## 6. 核心流程与并发控制

### 6.1 M1 预约、签到与释放

[SeatService](../backend/seat-service/src/main/java/edu/campus/seat/SeatService.java)先按院系、权限、开放日、时间和设备条件过滤。对候选时段 `[s,e)`，已有时段 `[a,b)` 与其相交的条件是 `a < e 且 b > s`。座位可订需要同时满足以下条件。

1. 教室、座位均启用且未注销。开始小时至少为当前小时，时长和开放范围有效。
2. 该座位没有相交且仍有效的预约。已签到记录在原时段内继续占用，违约释放或维修取消后排除。
3. 该室没有相交且未解除的整室占用，也没有任何尚未解除的维修封锁。

查座只读取快照。下单时先对对应 `seat_room` 行执行 `FOR UPDATE`，再核验权限与资源状态，最后保存预约和审计。整室占用与维修封锁取得相同的教室行锁，避免两个写入方各自读到空闲后同时成功。维修还先按工单取得事务级咨询锁，避免同一工单同时关联不同教室。

| 对外状态 | 数据依据 | 后续影响 |
| --- | --- | --- |
| `RESERVED` | 已创建，签到、违约、维修取消字段均为空 | 等待签到或后台处理 |
| `CHECKED_IN` | `checked_in_at` 有值 | 重复签到返回已有结果，维修保留签到事实 |
| `MISSED` | `missed_at` 有值 | 释放并计一次违约 |
| `CANCELLED_REPAIR` | `repair_ticket` 有值 | 以工单关联取消原因，免记违约 |

[SeatTime](../backend/seat-service/src/main/java/edu/campus/seat/SeatTime.java)将窗口起点取为 `max(starts_at, created_at)`，终点取为 `min(起点 + 15 分钟, ends_at)`。签到先锁教室再锁本人预约，按服务端时钟检查半开窗口，最后核对该教室当天的码。已到截止但后台尚未落库时，签到仍会被拒绝。

[SeatDeadlines](../backend/seat-service/src/main/java/edu/campus/seat/SeatDeadlines.java)每批选取最多 256 条候选，各自进入事务，按同一锁顺序复核。按截止释放、开放满 10 分钟提醒、开始前 15 分钟提醒的顺序处理。提醒时间戳与出箱记录同事务提交。维修取消只处理未结束且仍在截止前的未签到预约，已过期记录留给违约处理。

### 6.2 M2 从终审决定到占用确认

[ApplicationWorkflow](../backend/approval-service/src/main/java/edu/campus/approval/ApplicationWorkflow.java)以申请行锁保护状态转换。提交生成 `DEPT_PENDING`，初审通过进入 `VENUE_PENDING`。驳回进入 `REJECTED`，普通待审到期进入 `EXPIRED`。终审有在途操作号时，接口返回 `FINALIZING`，数据库仍保留待终审状态及原决定。

```mermaid
sequenceDiagram
    participant V as 场地审批人
    participant A as M2 审批
    participant S as M1 座位
    V->>A: 提交终审通过
    A->>A: 锁申请并复核权限、截止时间
    A->>A: 提交操作号、审批人、申请院系和说明
    A->>S: 按申请与操作号请求整室占用
    S->>S: 锁教室，读取已有回执或执行新判定
    S->>S: 提交占用结果与本次回执
    alt 成功
        S-->>A: 204
        A->>A: 核对操作号，批准并记录步骤与通知
        A-->>V: 已批准
    else 明确冲突
        S-->>A: 409 和原因
        A->>A: 清除本次操作，保留待审或按期限撤销
        A-->>V: 返回冲突原因
    else 应答丢失或服务暂不可用
        A-->>V: 503 正在确认占用
        A->>S: 恢复任务携原操作号再次请求
        S-->>A: 重放原回执或完成首次判定
        A->>A: 按确认结果结束本次操作
    end
```

[RoomOccupancy](../backend/seat-service/src/main/java/edu/campus/seat/RoomOccupancy.java)先核对 `attemptId` 对应的请求内容。已有匹配回执时直接返回原结果。首次请求才检查期限、院系、时段、维修与相交占用。冲突原因同样落库，事务提交后再返回 409。这样，原本失败的操作即使在座位后来空出后重放，结果仍保持一致。新的终审决定使用新操作号。

[ApprovalExpiry](../backend/approval-service/src/main/java/edu/campus/approval/ApprovalExpiry.java)将普通过期与在途确认分开处理。过期候选排除已有操作号的申请，锁定后再次复核。恢复任务通过 `SKIP LOCKED` 每批最多领取 20 条，领取后将下次重试时间延后 15 秒。即使首次成功的应答在截止后才恢复，M2 也能按原成功回执完成批准。

### 6.3 M3 工单与空间联动

工单状态由 [RepairOrders](../backend/repair-service/src/main/java/edu/campus/repair/RepairOrders.java) 管理，外部操作的进度由 [RepairCommands](../backend/repair-service/src/main/java/edu/campus/repair/RepairCommands.java) 单独持久化。下图展示业务状态，箭头中的“确认”包含读取 M1 回执。

```mermaid
stateDiagram-v2
    [*] --> REPORTED : 报修
    REPORTED --> ASSIGNED : 派单
    ASSIGNED --> ASSIGNED : 改派
    ASSIGNED --> IN_PROGRESS : 确认开工封锁
    IN_PROGRESS --> IN_PROGRESS : 改派
    IN_PROGRESS --> AWAITING_ACCEPTANCE : 完工
    AWAITING_ACCEPTANCE --> IN_PROGRESS : 退回返修
    AWAITING_ACCEPTANCE --> CLOSED : 验收并确认解除封锁
    CLOSED --> CLOSED : 报修人补评一次
```

1. **开工。** M3 保存 `START` 指令后调用 M1。[RoomRepairs](../backend/seat-service/src/main/java/edu/campus/seat/RoomRepairs.java)在一个事务内登记封锁、保存尚未结束的整室占用清单、处理受影响的个人预约、写审计与邮件。重复开工返回首次清单。M3 核对封锁存在、教室一致且仍有效后，更新工单并开始处理计时。
2. **通知。** 若清单非空，M3 在确认开工的事务中创建 `NOTIFY` 指令。[ApprovalRepairNotices](../backend/approval-service/src/main/java/edu/campus/approval/ApprovalRepairNotices.java)按清单定位申请人和场地审批人。即使 M2 尚未记录终审成功，也能按已生效的 M1 占用通知。通知延后时仍使用旧清单，避免误发给后来批准的申请人。
3. **完工与返修。** 每轮完工设置验收截止时间，退回则开始新一轮处理。两种动作均保留封锁。工单以 `cycle` 区分响应、处理、验收周期，改派沿用原周期，超时升级以 `(order_id, cycle)` 去重。缺少调度员时保留待通知的升级记录。
4. **验收。** M3 固化 `ACCEPT` 的操作者、评价或核验说明。M1 按工单登记解除标记并更新对应封锁的 `released_at`。M3 确认同室封锁确已解除后，才写入关闭、验收轨迹与通知。延迟到达的开工指令受解除标记约束。补评只更新业务评价与相关记录。

开工和验收命令待确认时，服务阻止与其冲突的工单变更。`NOTIFY` 独立重试，维修履约可继续。封锁解除后，M1 仍按其他工单、整室占用及开放规则计算可用性，保留历次取消事实。

## 7. 故障恢复与运行诊断

### 7.1 维修指令的重试与核验

[RepairDeliveryJob](../backend/repair-service/src/main/java/edu/campus/repair/RepairDeliveryJob.java)默认每 2 秒检查可恢复命令。领取时增加 `attempt_count` 和 `fencing_token`，设置 30 秒租约，将状态置为 `UNCERTAIN`。完成时校验当前令牌，较早的执行者即使在租约过期后返回，也无法覆盖后续处理结果。

| 现场情况 | 状态与处理 |
| --- | --- |
| 已登记、尚待投递 | `PENDING`。按下次执行时间领取 |
| 远端限流 | `RETRYABLE`。优先使用有效的 `Retry-After`，否则按退避间隔重试 |
| 连接中断、服务端故障或响应无法解析 | `UNCERTAIN`。保留原操作及操作者，开工与验收结合回执检查实际效果 |
| 已取得所需证据 | `SUCCEEDED`。业务终态与命令完成标记在同一事务提交 |
| 需人核查的客户端错误、回执与目标矛盾或达到重试上限 | `NEEDS_REVIEW`。暂停自动投递，保留错误码和进入核验的时刻 |
| 已保存的明确拒绝结果 | `REJECTED`。按拒绝结果展示，与尚待确认的操作分开处理 |

[RepairCommandPolicy](../backend/repair-service/src/main/java/edu/campus/repair/RepairCommandPolicy.java)的默认退避间隔依次为 2、5、10、20、30、60 秒，后续取 60 秒。默认预算为 20 次尝试、首次尝试起 900 秒，分别由 `CAMPUS_REPAIR_COMMAND_MAX_ATTEMPTS` 与 `CAMPUS_REPAIR_COMMAND_REVIEW_WINDOW_SECONDS` 控制。预算用尽或下次重试将超出时间窗时转人工核验。

核验接口重新检查当前权限、工单状态和原始决定。`START` 由当前有权维修员核验，`NOTIFY` 由所辖调度员核验。`ACCEPT` 由符合条件的原决定人核验，逾期后所辖且符合回避要求的调度员也可介入。核验重置尝试预算并记录 `COMMAND_REVIEWED`，原验收内容保持不变。

### 7.2 邮件与审计

业务代码调用 [Notifications](../backend/common/src/main/java/edu/campus/notification/Notifications.java) 将通知加入出箱，唯一键为 `(business_key, username)`。例如同一预约的到场提醒和催签采用不同事件键，同一工单影响同一申请时按收件人去重。

[MailDelivery](../backend/platform-service/src/main/java/edu/campus/notification/MailDelivery.java)使用 `FOR UPDATE SKIP LOCKED` 每次领取一条到期邮件，查询收件地址并交给 SMTP。成功标记 `SENT`。缺少邮箱或发送异常时记录原因，首次失败等待 15 秒，此后按指数退避，第 8 次失败标记 `FAILED`。邮件已被 SMTP 接受而本地结果尚未提交时，重试可能造成重复收信。出箱去重保证逻辑事件唯一，业务状态独立于实际收信次数。

[AuditLog](../backend/common/src/main/java/edu/campus/audit/AuditLog.java)追加账号、动作、资源类型、资源 ID、时间和说明。系统任务以 `system` 标记。维修取消同时关联个人预约和工单，查询时，系统将短单号解析为原资源 ID，按序号倒序返回最近 100 条匹配记录。运营人员可先从来源查询取得单号，再由有审计权限的人员追查操作次序。

### 7.3 常见问题定位

| 现象 | 先查什么 | 恢复与复核 |
| --- | --- | --- |
| 页面能登录，某一模块不可用 | 网关对应路径、目标容器就绪状态、数据库角色授权及内部依赖 | 对照 [Web 路由](../deploy/web.conf)，恢复目标服务后用原角色重查。M3 读取目录遇到服务端故障时可回退到地点快照，缺少当前院系时仅凭院系授权无法扩大访问范围 |
| 申请一直显示确认中 | `room_application.allocation_attempt`、`allocation_retry_at` 与 M1 的 `seat_hold_attempt` | 恢复内部链路后按原尝试读取结果，核对申请状态和教室占用 |
| 工单长时间同步 | 命令操作、状态、最近错误、租约、下次重试时间及 M1 封锁回执 | 区分自动恢复和待核验，核对令牌、实际教室、封锁及解除时间 |
| 工单已关闭仍无法预约 | 查座位来源、同室其他工单、整室占用、开放日和手动停用状态 | 按仍有效的限制处理，保留已解除来源和取消记录 |
| 应收到的邮件缺失 | 业务轨迹、升级接收人、`notification_contact`、`notification_outbox` 的状态和错误 | 区分尚未生成事件、等待接收人、等待重试与失败，修复地址或 SMTP 后核对实际邮箱 |

## 8. 环境、迁移与发布

### 8.1 环境边界

| 环境 | 运行方式 | 数据与时间 |
| --- | --- | --- |
| 本地开发 | 根目录 Compose，浏览器访问本机 Web 网关 | 独立数据卷，演示种子与 Mailpit。可配置 `CAMPUS_DEMO_INSTANT` |
| CI 临时整栈 | 每次运行使用独立 Compose 项目，结束清理临时资源 | 固定演示时间，构造并验证独立测试数据 |
| 常驻共享测试 | 主机 `campus-test`，入口 `/test/` | 保留历史记录，固定北京时间 2026-12-07 09:00，版本见 `/test/version.json` |
| 生产 | 主机 `campus-prod`，入口 `/` | 使用实际时间、独立凭据和持久卷，版本见 `/version.json` |

同一主机上的测试与生产分别使用独立网络、数据库卷、邮件卷和会话名。代理只向测试入口转交测试 Cookie。两者共享浏览器源，适合受信任的同一项目代码。线上服务配置和凭据由主机提供，仓库以[环境示例](../.env.example)说明配置项。预置账号首次初始化后，升级沿用库内账号与授权。默认接收邮件的 Mailpit 与外部 SMTP 的切换方式见[运行说明](../README.md)。

### 8.2 数据演进与兼容性

Flyway 迁移由独立的 `migrate` 进程应用。已执行脚本保持原状，后续版本追加迁移。种子按稳定标识幂等装载，服务启动前执行运行角色授权。当前迁移历史中与联动和恢复相关的节点如下。

| 版本 | 对数据的影响 |
| --- | --- |
| V1–V12 | 账号、场地、预约、审计、出箱、范围授权、整室占用、审批、维修与学生申请权限 |
| V13、V14、V16、V17 | 引入教学楼与地址、申请地址快照、三类公开单号及角色显示名 |
| V18–V20 | 共享会话、终审回执、解除标记、受影响申请快照和待确认终审 |
| V21–V23 | 持久化维修指令、重试状态、租约与执行令牌 |
| V24 | 保存调度验收说明，为历史待验收工单按最近完工时间加 24 小时补齐期限，缺少完工步骤时回退到报修时刻 |

结构评审要覆盖空库重放、含历史数据的增量升级、重复启动，以及旧版应用读取新结构。破坏兼容性的变更先增加兼容字段并迁移数据，待应用切换及回退窗口结束后再清理。

### 8.3 从提交到发布

1. [Build and test](../.github/workflows/check.yml) 在推送和合并请求时并行执行 Java 21 与 PostgreSQL 16 的后端验证，以及 Node.js 22 的前端测试、端到端类型检查与构建。
2. 两项通过后启动临时整栈，执行座位、管理、审批、维修和两类恢复脚本，准备测试数据，运行 Playwright，再检查业务观测记录。清理仅针对本次临时项目。
3. 推送至 `develop` 的运行通过上述检查后构建发布包，部署前再次比对分支头。最新提交经受限 SSH 入口送往共享测试，主机校验 GitHub OIDC 身份及包内容，在部署锁内执行备份、迁移、授权、服务切换、冒烟与历史记录核验。测试通过记录绑定 `SHA256SUMS` 和运行配置摘要。
4. [Production release](../.github/workflows/production.yml) 要求在 `develop` 手动指定已通过测试的最新完整提交号。`preview` 执行核验，`publish` 代表授权审批人批准发布。工作流和主机校验触发身份、运行次数、版本和测试结果，生产复用已验证的包，核对公开版本后记录 `prod-<提交号>` 标签。
5. 回退前确认上一版兼容现有结构并备份数据库。经批准整体切换前端及四个服务，保持数据库当前结构。随后检查各服务、版本以及已签到预约、已批准申请和已关闭工单。具体命令与既有演练记录见[线上发布与回滚手册](../deploy/online/README.md)。

## 9. 设计验证

| 设计风险 | 复现方法 | 观察点与代码入口 |
| --- | --- | --- |
| 相交边界、当前小时及签到竞态 | 固定时钟，安排临近结束时下单、到期签到、重复扫描 | [SeatServiceTest](../backend/integration-tests/src/test/java/edu/campus/seat/SeatServiceTest.java) 检查实际截止、预约与违约结果 |
| 两个写入方同时取得资源 | 真实 PostgreSQL 并发执行个人预约和整室占用 | [RoomOccupancyTest](../backend/integration-tests/src/test/java/edu/campus/seat/RoomOccupancyTest.java) 与 [ApplicationWorkflowTests](../backend/integration-tests/src/test/java/edu/campus/approval/ApplicationWorkflowTests.java) 核对互斥和审批状态 |
| 终审处理后回包丢失 | 丢弃 M1 已成功占用的响应，重启 M2 后恢复原操作 | [审批恢复脚本](../scripts/smoke-approval-recovery.py) 核对原尝试、回执及最终占用 |
| 旧执行者迟到、错误分类失当 | 构造过期令牌、限流、调用异常及回执矛盾 | [RepairCommandFencingTest](../backend/integration-tests/src/test/java/edu/campus/repair/RepairCommandFencingTest.java)、[RepairCommandPolicyTest](../backend/integration-tests/src/test/java/edu/campus/repair/RepairCommandPolicyTest.java) 与 [恢复脚本](../scripts/smoke-recovery.py) |
| 多张工单与整室批准相互覆盖 | 同室叠加限制，逐一验收并查询来源 | [RoomRepairsTest](../backend/integration-tests/src/test/java/edu/campus/seat/RoomRepairsTest.java)、[SeatSourceTest](../backend/integration-tests/src/test/java/edu/campus/seat/SeatSourceTest.java) 核对各来源独立性 |
| 页面与真实服务状态偏离 | 使用独立角色会话，经 Web 网关完成用户操作 | [前端组件测试](../frontend/tests)和[浏览器场景](../frontend/e2e/specs)核对操作入口、提示与回读结果 |

浏览器故障注入场景需要单独启用，默认流水线通过恢复脚本验证跨服务中断。执行条件见[端到端测试说明](../frontend/e2e/README.md)。

验证记录按[需求规格说明书](requirements.md)的编号关联测试环境、提交号、命令和实际结果。涉及远端回执时，同时保留发起方的操作状态与资源服务的生效记录。
