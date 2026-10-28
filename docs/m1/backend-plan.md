# M1 后端接口与模块实现规划书

- 文档编号：M1-BE-PLAN-01
- 编写日期：2026-10-28
- 适用仓库：campus-resource-platform
- 代码基线：develop，`e5edb282ae65c69dfcc6ffa6dd54ba8ffccf725f`
- 责任范围：M1 后端、M1 动态占用公共接口、公共层 D3 通知后端。
- 状态：**规划草案，待本人及相关成员评审；不代表业务接口已实现或团队已批准。**
- 本次变更范围：仅新增本文件；不改源码、数据库、正式 OpenAPI、团队分工或流水线，不提交、推送、发布。
- 文档目标：将课程要求分解为可分批实施、联调和验收的后端任务；明确每个接口的权限、输入输出、规则、依赖与测试。

## 1. 依据、事实与规划边界

### 1.1 依据

| 依据 | 本规划采用的内容 |
| --- | --- |
| 仓库外任务书（相对仓库根目录：`../Pj-任务书.pdf`） | M1附件的业务要求及课程的协作、测试、迁移、部署与伦理要求；M1细节见第5—6页 |
| 根目录 `AGENTS.md` | HTTP契约、服务数据隔离、人工评审、迁移、来源占用、有效测试 |
| `docs/requirements/baseline.md` | M1-01、M1-02、D1—D4、INT-01/02、OPS-01/02 |
| `docs/m1/frontend-plan.md` | 首轮接口草案、分页、时间、状态及前端协作约定 |
| `contracts/README.md`、`contracts/openapi.json` | 当前只有骨架契约；业务占用仍待共同确认 |
| `docs/adr/0001-bootstrap.md` | 四服务架构和公共层归属；该ADR仍为提案 |
| `backend/`、`frontend/src/modules/m1/`、`.github/workflows/ci.yml` | 实际代码和现有工程能力 |

任务书实际位置为仓库根目录的上一级：`../Pj-任务书.pdf`；相对本文件所在的 `docs/m1/` 目录为 `../../../Pj-任务书.pdf`。原PDF不复制进仓库，引用页码供人工核验。

本文区分三类内容：**任务书硬性要求**、**代码现状**、**待评审设计建议**。未经确认的取消规则、签到窗口、跨模块冲突策略等不得当作硬性需求实现。

### 1.2 已核实的代码现状

- 后端为 Java 21、Spring Boot 3.5.0、Maven 多模块；M1使用 Spring JDBC、MySQL、Flyway，不引入另一套框架重建服务。
- M1目前只有 `Application`、`SystemController`（`GET /api/m1/ping`）、`ErrorHandler`、配置文件、V1服务元数据迁移和ping测试；没有业务表和预约实现。
- `common/ApiResponse` 为 `{code,message,data}`，成功 `code=OK`；继续复用。
- M1本地默认端口8082；Compose中的端口与代理沿用现有配置，不随业务开发擅自调整。
- M1前端已经有座位查询和预约交互、组件及模块测试；尚未真正对接业务HTTP。旧前端计划中“占位页面”的描述不能作为当前实现事实。
- `loadSeats`期望数组；接口草案返回分页对象，需前端适配器提取 `data.items`。`createBooking`适配器需返回至少包含 `id` 的预约摘要。
- 正式认证、D2空间、D3通知、D4审计尚无完整实现；开发登录不等于M1已有可信身份和授权。
- CI有Maven验证和Compose冒烟，但现有跨模块链路仅为M2调用M1 ping，不是业务写回；测试/生产服务器部署仍是团队待办。

### 1.3 交付范围与不做事项

**本职责交付：**搜索、预约、取消、签到、提醒、违约、历史复用、运营查询、规则配置、来源追踪、M2/M3动态限制接口、D3通知与真实渠道对接，以及对应测试和迁移。

**协作而不重复建设：**D1用户/角色/权限、D2教室/座位/开放时间/院系主数据、D4审计检索、全组CI及生产发布。M1实现调用端、授权检查和必要事件，不接管其他模块数据库。

**暂不纳入基础版本：**自然语言Agent、微信小程序专用后端、复杂处罚积分、自动封禁、消息队列、分布式事务、全新网关。附加项以后通过同一公开API接入。

## 2. 需求追踪与模块分解

所有条目当前均为“计划/待实现”；阶段完成后应更新实际路径、PR及验证证据，不把本表当作完成证明。

| 子需求编号 | 对应基线 | 后端模块 | 主要验收条件 | 建议实现/验证位置 |
| --- | --- | --- | --- | --- |
| M1-BE-01 | M1-01、D1-01 | 身份与授权 | 无身份401；越权403或按统一隐藏策略404；不能伪造userId/院系 | `security/`；`security/AuthorizationTest` |
| M1-BE-02 | M1-01、M1-02、D2-01 | 座位查询 | 院系、开放时间、插座和三个来源限制共同生效 | `seat/`、`integration/space/`；`SeatQueryIntegrationTest` |
| M1-BE-03 | M1-01 | 预约规则 | 整点、正时长、默认最大4小时且可配置；服务端再次校验 | `policy/`；`ReservationPolicyTest` |
| M1-BE-04 | M1-01 | 创建预约 | 同座位重叠请求仅一个成功；幂等重试不重复创建 | `reservation/`、`occupancy/`；`ReservationConcurrencyTest` |
| M1-BE-05 | M1-01、M1-02 | 我的预约/取消/历史 | 仅本人、分页、重复取消一致；再约必须重新验证 | `reservation/`；`ReservationLifecycleTest` |
| M1-BE-06 | M1-01 | 每日教室码与签到 | 教室关联、日期有效、本人、窗口校验、限流、竞争安全 | `checkin/`；`CheckInIntegrationTest` |
| M1-BE-07 | M1-01、D3-01 | 提醒与到期任务 | 开始前15分、后10分、后15分三节点；停机补偿且不重复违约 | `job/`、`notification/`；`ReservationJobTest` |
| M1-BE-08 | M1-01 | 违约记录 | 未签到原子释放并只记一次；本人查询、不公开他人记录 | `violation/`；`NoShowConcurrencyTest` |
| M1-BE-09 | M1-02 | 运营统计 | 有管理范围权限、口径明确、零分母与依赖失败可区分 | `statistics/`；`StatisticsIntegrationTest` |
| M1-BE-10 | INT-01、INT-02 | 来源占用与释放 | 真实HTTP写回；指定来源解除；并存限制不误恢复 | `occupancy/`；`OccupancyContractTest` |
| M1-BE-11 | D4-01、INT-01/02 | 审计与追踪 | 记录主体、来源业务ID、时段、原因、traceId及结果 | `integration/audit/`；`AuditOutboxTest` |
| M1-BE-12 | D3-01 | 公共通知 | 模板、记录、去重、可重试、真实渠道、本人已读状态 | platform `notification/`；`NotificationIntegrationTest` |
| M1-BE-13 | 工程要求、OPS-01/02 | 迁移与交付 | 空库/升级通过、故意破坏测试能失败、版本及回退证据 | migrations、CI、smoke；见第12节 |

上述测试名是拟建名称，根路径为 `backend/m1-service/src/test/java/edu/campus/m1/`；D3测试在platform对应测试目录。

## 3. 服务边界与代码组织

### 3.1 数据及调用边界

| 提供方 | 权威数据/能力 | M1使用方式 |
| --- | --- | --- |
| D1（M3负责人） | 用户身份、角色、院系、服务身份 | 正式令牌验证和权限范围；认证方案共同确认 |
| D2（M2负责人） | 教室、座位、插座类型、开放日历、静态停用/注销 | HTTP批量查询/资格校验；保留版本或快照用于历史展示 |
| M1 | 个人预约、动态限制、签到、违约、预约策略 | 唯一动态占用写入方；本地事务保证一致性 |
| M2/M3 | 审批/维修业务事实 | 只能调用M1占用API；自身维护待同步/补偿状态 |
| D3（本职责，位于platform） | 通知模板、站内记录、投递记录、重试 | M1通过事件出站表调用；不跨库插入通知 |
| D4（M3负责人） | 统一审计记录和检索 | M1可靠投递关键操作事件；不可泄露令牌/签到码 |

空间登记、注销、开放时间及角色维护由D2/D1完成；M1提供预约规则配置，不另建重复主数据CRUD。

### 3.2 拟建目录

```text
backend/m1-service/src/main/java/edu/campus/m1/
├─ Application.java / SystemController.java / ErrorHandler.java（保留并扩展）
├─ security/                 身份接入、资源权限、服务调用者校验
├─ policy/                   预约规则、配置版本、时间校验
├─ seat/                     座位聚合查询
├─ reservation/              Controller / DTO / Service / Repository / 状态
├─ occupancy/                统一来源限制、互斥锁、内部HTTP接口
├─ checkin/                  每日教室码与签到
├─ violation/                违约记录和本人查询
├─ statistics/               管理查询和指标计算
├─ job/                      持久任务扫描、到期、超时、租约
├─ notification/             M1事件与D3调用适配
└─ integration/              space/、audit/及HTTP客户端
backend/platform-service/src/main/java/edu/campus/platform/notification/
└─ api/、service/、repository/、channel/、job/、dto/
```

按功能包组织，Controller负责解析和授权入口，Service负责规则及事务，Repository负责参数化SQL；不把预约规则放在Controller或前端。复用现有 `ApiResponse`；仅确有跨服务复用时才评审修改common。验证、认证、邮件和数据库测试依赖按任务加入，不预先引入无关中间件。

## 4. 接口通用契约（建议，需评审）

### 4.1 基础约定

- 用户API前缀 `/api/m1`；D3前缀 `/api/platform/notifications`；内部API即使使用 `/internal/` 也必须验证服务身份，不靠路径保密。
- 沿用 `{code,message,data}`。所有ID作为不透明字符串；由后端生成，前端不依赖具体编码。
- 创建成功建议HTTP201，普通读取/操作HTTP200；错误使用真实HTTP状态，不能全部返回200。
- 时间为带偏移ISO 8601；业务时区 `Asia/Shanghai`，存储建议UTC且应用/JDBC会话配置一致。日期展示与整点判断以业务时区为准；时段统一 `[startTime,endTime)`。
- `page`从1开始，`size`默认20、上限100；返回 `{items,total,page,size}`，固定次级ID排序防分页抖动。
- 用户身份来自验证后的认证上下文，不接受客户端提交的userId、role、department作为授权依据。管理范围也从可信上下文取得。
- 用户写操作建议使用 `Idempotency-Key`；创建预约及内部限制写入必须支持。身份/服务主体、操作、key组合唯一；保存请求指纹与业务结果关联。
- 同key同请求重放既有操作结果；同key不同请求返回409 `IDEMPOTENCY_KEY_REUSED`。查询当前状态使用资源详情，不把旧响应当作最新状态。
- 网络超时是“结果未知”，客户端保留原key重试或查详情，不换新key盲目重试。key保留周期、容量清理需在上线前配置并写入契约。
- 前端的 `canCancel/canCheckIn` 仅是提示；执行时后端仍需授权和状态检查。
- 返回/传递traceId，日志不得记录完整令牌、密码、每日签到明文码或用户联系方式。

### 4.2 错误类型

| HTTP | 建议业务code | 使用场景 |
| --- | --- | --- |
| 400 | VALIDATION_ERROR / INVALID_TIME_RANGE | 缺字段、非整点、非法分页、无效时间 |
| 401 | UNAUTHENTICATED | 未登录、无效/过期凭据 |
| 403 | FORBIDDEN / DEPARTMENT_FORBIDDEN | 操作或院系无权限 |
| 404 | RESOURCE_NOT_FOUND | 不存在或按团队统一策略隐藏越权资源 |
| 409 | SEAT_UNAVAILABLE / RESERVATION_STATE_CONFLICT | 座位重叠、状态发生变化 |
| 409 | IDEMPOTENCY_KEY_REUSED / SOURCE_VERSION_CONFLICT | 幂等key误用、来源指令版本冲突 |
| 422 | CHECK_IN_CODE_INVALID / CHECK_IN_WINDOW_CLOSED | 已解析但签到业务条件不满足；是否统一400需前端确认 |
| 429 | RATE_LIMITED | 签到码猜测或接口滥用；返回重试提示 |
| 503 | DEPENDENCY_UNAVAILABLE / TEMPORARILY_UNAVAILABLE | D1/D2不可用、锁竞争超时且操作未提交 |

503必须依据执行阶段判断：外部代理超时不能保证“未提交”。前端 `definitive=true` 只能用于明确未创建的业务拒绝或已确认结果。建议协同改进 `shared/api.js` 以保留status/code，但本规划不修改前端文件。

## 5. M1用户与管理API规划

以下接口均为拟实现；除ping外未进入正式契约。首轮路径优先与前端草案保持一致。

### 5.1 查询、预约及历史

| 编号 | 方法与路径 | 关键输入 | data主要字段 | 权限/规则 |
| --- | --- | --- | --- | --- |
| BE-API-01 | GET `/api/m1/reservation-options` | 无 | maxDurationHours、hourStep、timeZone、可预约范围、策略版本 | 已认证用户；值来自权威配置，不前后端重复硬编码 |
| BE-API-02 | GET `/api/m1/seats` | roomId、startTime、endTime、hasSocket?、page、size | items：seatId、seatNo、roomId、roomName、hasSocket、socketType、available、unavailableReason | 院系/开放/静态停用及动态限制；不暴露他人预约主体 |
| BE-API-03 | POST `/api/m1/reservations` | Idempotency-Key；seatId、startTime、endTime | ReservationView | 本人；原子互斥；roomId由座位权威信息取得，不信任请求伪造 |
| BE-API-04 | GET `/api/m1/reservations/mine` | page、size、status?、from?、to?、scope? | ReservationView分页 | 只查本人；scope建议upcoming/history/all，定义日期过滤语义 |
| BE-API-05 | GET `/api/m1/reservations/{id}` | id | ReservationView | 本人；结果未知时可查；管理详情使用专门受控入口 |
| BE-API-06 | POST `/api/m1/reservations/{id}/cancel` | id；可选reason | 最新ReservationView | 本人、允许取消窗口；重复取消返回既有取消状态，无重复释放/通知 |
| BE-API-07 | POST `/api/m1/reservations/{id}/check-in` | id、code；Idempotency-Key | 最新ReservationView | 本人、正确教室/日期/窗口、限流、与违约任务串行决策 |
| BE-API-08 | GET `/api/m1/violations/mine` | page、size、from?、to? | id、reservationId、occurredAt、reason、记录状态 | 仅本人；不默认实施封禁/扣分 |

`ReservationView`建议包含：`id,seatId,seatNo,roomId,roomName,startTime,endTime,status,canCancel,canCheckIn,createdAt,checkedInAt,cancelReason,policyVersion`；时间/取消原因等不存在时允许null，正式契约需标明必填与可空。

历史复用不单设“无条件重新预约”接口：前端从历史提取seatId和偏好，选择未来时间后调用BE-API-03，重新检查资格与可用性。被删除/停用的空间保留历史快照，但不能继续预订。

插座查询保留前端 `hasSocket` 布尔兼容；D2建议提供 `socketType=NONE/FIXED/MOBILE_RAIL`，是否允许多类型集合由D2确认，不由M1自行改主数据。

### 5.2 管理和教室屏幕

| 编号 | 方法与路径 | 输入/输出 | 权限与验收重点 |
| --- | --- | --- | --- |
| BE-API-09 | GET `/api/m1/admin/reservation-policy` | 当前配置与版本 | 规则查看权限 |
| BE-API-10 | PUT `/api/m1/admin/reservation-policy` | maxDurationHours、预约范围、expectedVersion等；返回新版本 | 专门配置权限；参数校验、乐观版本冲突、审计；不修改D1角色 |
| BE-API-11 | GET `/api/m1/admin/rooms/{roomId}/check-in-code` | 当日教室码/二维码载荷、有效区间 | 限该教室管理员/受控屏幕身份；Cache-Control:no-store；普通学生不能远程取码 |
| BE-API-12 | POST `/api/m1/admin/rooms/{roomId}/check-in-code/rotate` | 原因；返回新码版本 | 可选增强项：泄露应急换码；审计但不记明文；旧版本立即失效 |
| BE-API-13 | GET `/api/m1/admin/reservations` | roomId?、日期、status、page、size | 授权范围内预约分页；最小必要用户标识 |
| BE-API-14 | GET `/api/m1/admin/statistics` | from、to、roomId?、粒度 | 预约量/小时、签到量、违约量/率、有效容量与口径标识 |
| BE-API-15 | GET `/api/m1/admin/occupancies` | roomId、时间范围、sourceModule?、page、size | 来源、业务ID、时段、原因、生命周期、traceId；受控追踪 |

管理员不是天然拥有所有教室访问权，必须叠加资源管理范围。违约纠错/申诉建议先明确人工处理流程；若增设API，单独评审并留修正记录，不直接删除事实。

## 6. M2/M3来源占用API与补偿协议

### 6.1 拟定接口

| 编号 | 方法与路径 | 输入/输出 | 安全与幂等 |
| --- | --- | --- | --- |
| BE-INT-01 | PUT `/api/m1/internal/occupancies/{sourceModule}/{sourceId}` | roomId、startTime、endTime、reason、sourceVersion、desiredState=ACTIVE/RELEASED；返回占用记录和接收版本 | 可信服务身份；M2只写M2、M3只写M3；同版本同请求返回同结果 |
| BE-INT-02 | GET `/api/m1/internal/occupancies/{sourceModule}/{sourceId}` | 返回当前状态、版本、时段、最后操作结果 | 来源服务本人或授权运维；用于超时后对账 |

建议以“来源业务聚合 + 单调递增版本 + 期望状态”表达占用与释放，降低请求乱序风险，而不是提供一个可清空全室状态的DELETE接口。M1自身预约走内部Service，不允许外部伪装sourceModule=M1。

首版假设一个sourceId对应一个教室时段；如业务支持同一申请多教室/多时段，必须在契约中引入稳定 `sourceItemId`，唯一键随之调整，不能复用sourceId覆盖不同资源。

### 6.2 必须满足的处理规则

1. 来源认证、载荷验证、版本去重和本地状态写入在受控边界内完成；`sourceId`不能只凭客户端自由声明后跨来源操作。
2. 高版本释放先到时保存RELEASED墓碑，后到的低版本创建不得重新占用。相同版本不同载荷返回409；低版本返回可辨识的STALE结果及当前版本，调用方不无限重试。
3. 同一来源不能静默改教室或时段；如允许变更，锁定旧新范围并原子更新，否则明确409要求新来源项。首版建议不支持就地改范围。
4. M2审批以M1确认占用成功为对外“已生效”的条件；超时保留SYNC_PENDING并查询/重试，不能误报已通过且占用有效。
5. M3进入维修时必须可靠触发限制；同步失败应显示同步异常并重试/告警，不能声称已经下架。安全措施/人工关闭流程需与D2/M3确认。
6. 释放只变更本来源；其他M1预约、M2占用、M3维修及D2静态停用仍生效。一次工单验收不能恢复另一个未验收工单的限制。
7. M3截止时间不明时建议支持无明确结束的限制，查询按无限未来处理，必须显式验收释放；不能按预计完工时间自动恢复。该语义需共同确认。
8. M2时段到期后不阻挡未来时段；保留来源记录可追溯。拒绝/撤销可对未曾创建的来源写入释放墓碑，以抵御乱序。
9. 本地事务提交后返回；远端调用、出站重试不放在长数据库锁事务中。重试设置退避、上限/告警、人工补偿入口和对账任务。

**待决策的冲突政策：**建议M2与已有个人预约冲突时拒绝审批占用；M3优先阻止新预约，但已有预约是否取消/通知及已签到人员处置需形成ADR。在政策未确认前，不实现强制覆盖个人预约，不把维修冲突视为普通无冲突成功。

## 7. 数据模型、事务和生命周期

### 7.1 M1拟建表

| 表 | 关键内容/约束 | 用途 |
| --- | --- | --- |
| reservation | id、user_id、seat_id、room_id、start/end、status、policy_version、空间展示快照、时间戳 | 预约事实；用户+时间及房间/座位+时间索引 |
| occupancy | 来源模块/业务ID、room_id、可空seat_id、start/end、ACTIVE/RELEASED、source_version、原因、trace_id | M1座位级、M2/M3房间级统一动态限制；来源唯一约束 |
| reservation_policy | 配置值、版本、变更人、更新时间 | 规则权威；历史预约保留生效版本 |
| room_checkin_code | room_id、business_date、version、有效区间、安全凭据材料 | 每教室每日唯一；无明文日志；轮换可失效 |
| checkin_record | reservation_id唯一、checked_in_at、码版本、trace_id | 幂等签到审计，不保存用户输入明文码 |
| violation_record | reservation_id+type唯一、发生时间、原因、修正状态 | 超时只记一次；纠错保留轨迹 |
| idempotency_record | principal、operation、key唯一；request_hash、resource_id、响应关联、保留期 | 防重复与结果恢复；与业务同事务 |
| scheduled_task | 类型、reservation_id、due_at、状态、重试、lease_until | 节点任务持久化；任务类型+预约+版本唯一 |
| outbox_event | event_id唯一、业务ID、事件类型、必要载荷、重试、租约、状态 | 可靠投递D3/D4；远端失败不回滚已提交预约 |
| room_write_guard | room_id主键 | 序列化同室所有动态写入，首版优先正确性 |
| user_write_guard | user_id主键（按政策启用） | 若限制同用户重叠预约，用于跨教室原子互斥 |

跨服务ID只保存引用，不创建跨数据库外键。每个状态有created/updated时间及必要索引。所有DDL通过新Flyway脚本，不能在Service启动时临时建业务表。

### 7.2 并发方案（首版建议）

- 不使用“先SELECT发现空闲，再无锁INSERT”，也不把时间区间冲突误认为能由普通唯一索引完全解决。
- 首版采用MySQL本地事务中的房间写锁：所有创建、取消、签到、违约、完成及M2/M3变更走同一协议。粒度较粗，但便于课程规模验证；有性能数据后再优化到细粒度。
- guard按稳定主键幂等创建后锁定；查询重叠必须采用一致的当前读/明确隔离级别，避免等待锁后继续读旧快照。实现时验证MySQL实际隔离行为。
- 全局锁顺序统一：幂等/来源入口 → 如适用用户guard → 按roomId排序的房间guard → 按ID排序的业务行；任何路径不反向取锁。已有资源先只读定位，再加锁重读验证。
- 判断重叠：`existing.start < requested.end AND (existing.end IS NULL OR existing.end > requested.start)`；区间首尾相接允许。
- 同一事务写入预约、占用、幂等结果、节点任务和outbox。失败全部回滚；并发验收必须查最终数据库事实，不只比较HTTP返回。
- 限制同一用户跨座位重叠预约属于待确认政策；若启用，单有房间锁不足以覆盖跨室竞争，需user guard及对应测试。
- D1/D2远程调用在取本地长锁前完成；空间信息在检查与提交间变化仍有竞态，不宣称本地锁可解决跨服务原子性。D2版本校验/短期资格凭证或变更协同方案必须在ADR确定；D2停用后应触发对账/取消处理。
- 业务写入依赖身份/空间无法确认时失败关闭；不把D2超时当作“空房间/可预约”。历史读可使用标明的快照。

### 7.3 预约状态机

| 原状态 | 触发 | 目标状态 | 同事务副作用 |
| --- | --- | --- | --- |
| 无 | 创建成功 | RESERVED | 占用、任务、幂等结果、审计事件 |
| RESERVED | 本人满足窗口取消 | CANCELLED | 仅释放M1来源、作废未执行提醒、通知/审计 |
| RESERVED | 合法签到 | CHECKED_IN | 签到记录、取消未签到提醒资格、审计 |
| RESERVED | 达到未签到截止点 | NO_SHOW | 自动取消效果、释放、唯一违约、通知/审计 |
| CHECKED_IN | 预约结束 | COMPLETED | 结束M1占用、审计 |

NO_SHOW表示“因未签到自动取消”的终态，用以区别主动CANCELLED；终态不可恢复，历史复用必须新建预约。系统长时间停机跨过结束时间后，仍未签到的RESERVED必须按NO_SHOW补处理，不能错误标记COMPLETED。

建议取消仅允许开始前；签到建议从开始时刻至开始后15分钟之前，即 `[start,start+15min)`；恰好截止时不可签到。两项均为**待确认建议**，不是任务书已限定的规则。使用可注入Clock和锁内统一判定，使同一边界时刻不能既签到成功又产生违约。

政策变更不追溯改变已有预约截止时间；预约创建时保存有效规则版本和已计算任务时间。默认4小时是任务书明确要求；15/10/15分钟先按规定实现，不默认开放任意修改。

## 8. 签到、定时任务与通知可靠性

### 8.1 每日教室码

- 按业务日期和教室生成，日期切换自动换码；生成流程支持幂等初始化/按需获取，重启不造成同日无故换码。
- 码长度、随机性和有效期经安全评审确定；使用安全随机数及安全存储，校验材料与展示所需密文分离或采用经评审的可验证生成方案。密钥只通过部署配置引用，禁止入库明文或入Git。
- 限定教室屏幕/管理员读取；学生在教室看码后提交，不能通过预约API获取明文码。
- 对用户和来源IP限流，记录异常但不记录猜测码；跨教室/昨天/已轮换的码失败。
- 每日码可能被转发，不能声称严格证明物理到场；首版采用任务书要求，并记录该局限与隐私/防作弊权衡，不额外采集定位或人脸。

### 8.2 持久任务

| 任务 | 到期时间 | 执行前复核 | 结果 |
| --- | --- | --- | --- |
| START_REMINDER | start−15分钟 | 预约仍有效；不晚于开始补发过时提醒 | 产生D3通知事件 |
| LATE_REMINDER | start+10分钟 | RESERVED且未签到、尚未到违约截止 | 再次提醒 |
| NO_SHOW_CHECK | start+15分钟 | 锁内仍为RESERVED | NO_SHOW、释放、违约、通知 |
| COMPLETE_CHECK | end | CHECKED_IN | COMPLETED、结束占用 |

采用数据库到期扫描及租约认领，支持多实例和宕机恢复；不只依赖内存定时器。状态写入和任务完成同事务或以条件更新防重。扫描频率/允许处理延迟作为部署参数和验收指标显式配置，不能承诺零延迟。

若创建预约时已进入开始前15分钟区间：建议立即生成一次开始前提醒；若开始已过则不允许新建。停机恢复优先处理最终状态，跳过已失效的前置提醒，并记录跳过原因。外部发送前再次检查适用状态，但承认在途消息与取消可能发生极短竞态，模板提示以当前系统状态为准。

### 8.3 D3通知接口（本职责，位于platform）

| 编号 | 方法与路径 | 输入/输出与规则 |
| --- | --- | --- |
| D3-API-01 | POST `/api/platform/internal/notifications` | 受信服务提交eventId、recipientId、templateCode、variables、businessRef、渠道；按来源+eventId+接收人+渠道去重；返回持久接收记录 |
| D3-API-02 | GET `/api/platform/notifications` | 当前用户分页、read筛选；只返回本人的脱敏记录 |
| D3-API-03 | GET `/api/platform/notifications/unread-count` | 当前用户未读数量 |
| D3-API-04 | GET `/api/platform/notifications/{id}` | 本人通知详情；业务跳转再次经过目标模块授权 |
| D3-API-05 | POST `/api/platform/notifications/{id}/read` | 本人幂等标记已读；不得等价于“已投递” |
| D3-API-06 | GET `/api/platform/admin/notification-templates` | 通知管理员查看模板、版本、启用渠道 |
| D3-API-07 | PUT `/api/platform/admin/notification-templates/{code}` | 校验允许变量、内容、版本并审计；首版可先采用版本化种子模板，在线编辑为后续增强 |
| D3-API-08 | GET `/api/platform/admin/notification-deliveries` | 脱敏失败/重试记录、时间和业务筛选；管理权限 |
| D3-API-09 | POST `/api/platform/admin/notification-deliveries/{id}/retry` | 仅可重试状态；幂等、审计，不能重复发送已确认成功记录 |

D3拟建 `notification_template`、`notification`、`notification_delivery` 三类表；投递记录含渠道、状态、attempt、nextRetry、leaseUntil、providerMessageId与脱敏错误。其Flyway版本由platform共同维护，不使用M1迁移目录。

首版渠道建议“站内记录 + 邮件”，用真实测试邮箱完成收件验收；SMTP仅在本地容器接收不等于真实推送已交付。邮件凭据、用户联系方式获取和可用测试收件人由团队提供并通过安全配置注入。

M1本地outbox先调用D3；D3持久接收成功不等于邮件已送达，须分别记录状态。采用至少一次投递、业务去重；外部邮件供应商如不支持幂等，在“发送成功但确认丢失”时可能重复，不能承诺端到端exactly-once。保留可观测证据及补偿流程。

## 9. 运营口径、隐私与审计

### 9.1 建议统计定义

- 时间过滤、统计时区和截断边界统一；跨日预约按报告区间的交集累计小时。
- 创建预约量、主动取消量、未签到量分别统计，不混为成功使用量。
- 预约占用小时：按定义纳入有效预约的区间交集；历史取消/违约需使用生命周期信息计算，不直接用最终状态推断过去所有占用时长。
- 签到预约小时只能称“签到预约时长”，无离座检测时不能声称真实学习/实际在座时长。
- 违约率建议为“该区间开始且已到签到截止点的预约中，NO_SHOW数量 / 同口径应签到预约数量”，排除截止前主动/系统取消，正式分母须运营方确认。
- 可预约容量小时需要D2开放日历与静态有效性历史，再扣除M2/M3限制的区间并集；重叠限制不得重复扣减。D2无历史数据时返回容量暂不可用/覆盖范围，不伪造历史使用率。
- 分母为0时rate返回null并标明原因，不输出误导性0%；依赖失败返回明确错误或显式partial，不当作真实零数据。

### 9.2 伦理与审计边界

普通学生不能看到他人身份、违约或通知；运营仅展示所需粒度，用户信息按授权脱敏。审计保留主体/角色、资源、来源、时间、动作、结果、traceId；不保留密钥、码明文及完整邮件正文。

违约记录保留期限、人工纠错、误判申诉与管理员查看范围列入待决策；任务书只要求记违约，不据此擅自引入自动禁用账号等处罚。个人课程论文应记录真实选择、测试和残余风险，不能提前编造已发生的实践。

## 10. 关键待决策清单与协作顺序

| 编号 | 议题与建议 | 参与方 | 阻塞阶段 |
| --- | --- | --- | --- |
| Q01 | 正式令牌验证、服务凭据、权限名、院系及管理员范围；复用D1方案 | D1、M1/M2/M3 | 所有业务API上线前 |
| Q02 | D2批量接口、开放日历、插座类型、停用变更通知/版本；不跨库 | D2、M1前后端 | 查询/创建 |
| Q03 | 预约提前范围、跨日、同用户重叠、频次限制；不凭空加限制 | M1前后端、组内 | 规则与数据库互斥 |
| Q04 | 取消截止、签到开始边界及午夜码日期归属 | M1前后端 | 取消/签到 |
| Q05 | M2冲突拒绝还是调度；M3对现有预约/已签到的影响 | M1/M2/M3、D2 | 跨模块有效写回 |
| Q06 | 来源版本、墓碑、无结束维修、多资源sourceItemId、补偿责任 | M1/M2/M3 | 占用契约 |
| Q07 | 真实通知渠道、联系方式来源、模板变量、去重及保留周期 | D1、D3、M1前端 | 提醒端到端 |
| Q08 | 使用率/违约率口径、历史容量、隐私、纠错及保留周期 | 运营角色代表、D2、D4 | 统计与正式交付 |
| Q09 | develop/main规则与CI触发、部署窗口、Java21及Docker测试环境 | 全组/工程负责人 | 合并及集成 |

先确认Q01—Q04与首轮OpenAPI；Q05—Q06单独形成占用与补偿ADR。未确认事项允许定义接口端口与测试替身，但只能标明“开发中/模拟联调”，不能把stub接入当作真实验收。按同一仓库分支约定开短期分支，文档不替团队自动改定主分支策略。

## 11. 分期实施与可独立评审的任务包

不擅自承诺日期；以下按依赖排序，工期由本人结合组员接口交付时间评估。

| 阶段/任务包 | 工作范围与建议分支 | 前置依赖 | 阶段验收/退出条件 |
| --- | --- | --- | --- |
| P0：契约与环境 | `docs/m1-backend-contract`：确认Q01—Q04、第一批OpenAPI、规则ADR；核验Java21/Maven/Docker | 前端/D1/D2参与 | 每接口有字段/错误/权限示例；本地及CI基础验证可跑；待决策显式保留 |
| P1a：基础与规则 | `feat/m1-policy-auth`：身份适配、授权、统一异常、策略、V2迁移 | P0 | 401/403与规则边界测试；空库可迁移 |
| P1b：查询与预约闭环 | `feat/m1-reservation-core`：BE-API-01—06、M1占用、幂等、历史字段 | D2可联调、P1a | 真MySQL并发唯一成功；前端查询→预约→取消；结果未知重放一致 |
| P2：来源限制集成 | `feat/m1-source-occupancy`：BE-INT-01/02、来源追踪、乱序/补偿 | Q05—Q06、P1b | M2/M3真实HTTP、并存限制、墓碑/版本与失败恢复测试 |
| P3a：D3通知 | `feat/d3-notification`：D3接口、迁移、模板、邮件、重试 | Q07、platform共同评审 | 去重/越权/失败恢复；真实收件证据 |
| P3b：签到与任务 | `feat/m1-checkin-jobs`：每日码、签到、15/10/15节点、违约、完成 | Q04、P1b、P3a | 可控时钟边界、任务重启、多实例、签到/违约竞争；通知端到端 |
| P4：管理与统计 | `feat/m1-operations`：配置、预约管理、统计、来源检索 | Q08、业务事实稳定 | 管理范围和明确口径；缺数据不伪造；历史复用验收 |
| P5：完整交付 | `test/m1-delivery`：smoke、CI覆盖、迁移演进、版本/回退与演示材料 | 所有必需项 | 第12节验收通过；未通过项不能标完成 |

P3a可在契约确定后与P2并行，但不得多人无协调修改platform共享文件/迁移版本。每阶段可拆小PR，避免一次提交全部实现。

### 每个任务交给AI时的最小说明

1. 需求编号、目标行为、允许修改目录和禁止修改范围。
2. 已确认契约与仍待决定事项；不让AI自行发明跨模块政策。
3. 正常、边界、失败、越权、并发验收案例；指定真实MySQL或真实HTTP场景。
4. 迁移/兼容影响、回退方案、测试命令与证据文件位置。
5. 人工检查后才提交；公共层/schema/跨模块PR由相关方评审，冲突由人解决。

## 12. 测试矩阵与完成标准

### 12.1 必测场景

| 测试层次 | 必须证明的行为 |
| --- | --- |
| 规则单测 | 非整点、非正时长、超上限、时区、相接不冲突、跨日政策、配置版本不追溯 |
| Web/权限 | 401、403/404、错误响应形状、分页边界、伪造userId、跨院系、管理范围、服务身份冒充 |
| 真MySQL集成 | Flyway、外键/唯一约束、事务回滚、隔离级别、来源唯一、同key不同载荷 |
| 并发 | 同座位同时间N个用户只一条成功；创建与M2/M3写入竞争；取消/签到/违约竞争；按政策测试同用户跨室 |
| 时间与重启 | start−15、start+10、start+15、end边界；跨午夜码；停机跳过无效提醒并补违约；多worker不重复处理 |
| 跨模块HTTP | M2审批实际阻挡、撤销释放；M3维修全室阻挡、验收一单不解除另一单；超时成功后重试/乱序 |
| 通知 | 接收幂等、邮件失败重试、状态不混淆、真实收件、越权已读被拒绝 |
| 数据与统计 | 已删除空间历史、限制并集、取消前后时长、零分母、D2历史缺失 |
| 失败注入 | D1/D2断连、D3/D4不可用、事务中断、租约过期、响应丢失；不出现双预约或无故恢复 |

单测可mock外部依赖，不能mock掉正在验收的业务逻辑；数据库并发不能用内存集合或H2结果冒充MySQL。建议评审引入Testcontainers MySQL或独立测试Compose，保证CI可用。若集成测试命名为`*IT`，须显式配置Failsafe绑定verify并确认实际执行数量，不能仅新增文件后误以为CI已覆盖。

### 12.2 测试有效性证据

在隔离的临时测试分支/工作区，暂时破坏重叠判断、身份过滤或截止条件之一，观察对应测试失败；恢复实现后再跑通过。记录命令、失败断言、修复后结果及提交标识；不得把故障版本合入主线或影响共享环境。

### 12.3 迁移与部署

- M1现有V1保留；建议依次新增核心表、签到/任务、统计所需字段迁移，实际版本在PR前检查避免冲突。platform的D3迁移使用其独立版本序列。
- 分别测试空库→最新、已有V1→最新、含旧预约数据→新版本；保留历史数据和状态语义。
- 种子数据脚本化、幂等并与业务迁移分离；不造真实用户数据、不提交凭据；演示数据由各服务公开接口/本服务脚本建立。
- 回退优先“旧应用可兼容的新schema”，避免破坏性DDL；不可逆变更另设备份和演练，不承诺自动数据库降级。
- CI命令沿用 `mvn -B -f backend/pom.xml verify` 并补所需测试依赖/插件；`scripts/smoke.py`在团队评审后加入业务HTTP链路。
- 协同工程负责人调整提交触发、测试门禁与全服务部署依赖；目前integration job与backend/frontend并列，不把它误称为测试通过后的生产部署链。
- 前端M1模块测试需协同纳入实际运行命令；通知、迁移和接口变更须同步契约测试。
- 测试环境全组自动部署、生产人工批准、tag/SHA追溯、串行部署窗口由工程负责人实现，M1提供健康检查、参数、迁移兼容和回退验证。

### 12.4 最终验收清单

- [ ] 所有必需API实现并经人工评审；正式OpenAPI与返回一致，未实现增强项明确标记。
- [ ] 查询→预约→签到/取消→历史、违约、配置及管理统计闭环真实可用。
- [ ] M2/M3真实网络写回与来源追踪通过；多限制解除及乱序不破坏正确性。
- [ ] 三个提醒/违约时间点、真实推送、任务恢复和边界竞争验证完成。
- [ ] 角色/院系/资源范围/本人数据保护通过；dev模式不进入正式交付认证。
- [ ] Flyway空库和升级、种子幂等、旧应用兼容回退有证据。
- [ ] CI实际执行关键测试；破坏性测试验证证据存在；无把mock当端到端的假验收。
- [ ] 演示全新部署、提交触发测试、schema演进、发布回退、跨模块状态写回。
- [ ] 每条需求关联实际文件、测试及PR；伦理决策与残余风险如实记录。

## 13. 首个可执行任务建议

先开 **M1-BE-CONTRACT-01：首轮契约确认与数据不变量设计**，仅涉及 `docs/m1/`、经评审的 `docs/adr/` 和 `contracts/`：

1. 与前端确认BE-API-01—06的字段、分页、错误码和幂等重试。
2. 与D1确定可信身份上下文；与D2确定空间查询、院系和开放日历边界。
3. 确认预约时间、取消、同用户重叠政策；画出预约/占用状态及并发事务边界。
4. 形成首批DDL设计和测试场景后再编码，保留M2/M3来源扩展能力。

**此文档是实施依据草案，不是实现完成报告。日期安排、未确认政策、真实通知渠道及生产配置仍需团队决定；任何未验收功能继续保留待办状态。**
