# M1后端接口与数据模型：个人沟通提案

- 日期：2026-10-28；关联：[实现规划第10节](backend-plan.md#10-关键待决策清单与协作顺序)。
- 定位：未经组内沟通的个人建议，不是团队决定或正式OpenAPI，不代表已实现。
- 范围：只新增本文；保留原规划、前端、源码、迁移和contracts文件原样。
- 依据：AGENTS.md、frontend-plan.md第3节、Index.vue、seatQuery.js、reservation.js、MyReservations.vue、shared/api.js。
- 阅读方式：“对齐”表示沿用已有前端草案或代码；“建议”表示M1视角的候选方案；“待定”表示上线前需协商。

## 1. 对已有前端的具体承诺

| 已有事实 | 本方案 |
| --- | --- |
| request返回body.data | HTTP保留外层`{code,message,data}`，成功code=`OK` |
| loadSeats(filters)必须返回数组 | HTTP仍对齐分页草案；适配器将data.items传给组件 |
| loadMyReservations()无参数，也通过createSeatQuery检查数组 | 同样需要数组适配；当前没有翻页参数/控件，不能把第一页冒充全部记录 |
| createBooking只提交seatId/startTime/endTime | 不增加JSON必填字段；用户来自认证，教室来自D2 |
| 创建成功结果必须有id | 返回含id的完整预约摘要 |
| definitive=true才表示确定未创建 | 只对保证事务未提交的明确拒绝设置；超时、解析失败、一般5xx保持未知 |
| 我的预约使用buildingName、roomName、seatNo及五种状态 | 补充buildingName可空字段；沿用RESERVED/CHECKED_IN/CANCELLED/COMPLETED/NO_SHOW |
| 前端草案取消无业务请求体 | 首版取消无体，不要求reason |
| 前端插座筛选为hasSocket | 保留布尔筛选；socketType只作为可选扩展 |

注意：字段兼容不等于已接入。现有页面通过props等待真实适配器；分页、规则动态读取、取消入口尚需后续前端工作。本次不修改它们。

## 2. 首轮HTTP契约候选

### 2.1 共同约定

认证先表达能力，不擅定JWT字段：M1需要可信`userId、departmentIds、roles、managedRoomIds/管理范围`。Bearer验证方式、公钥/自省、服务凭据由D1决定；拒绝仅信任请求体userId或裸X-User-Id。学生只操作本人预约，管理员按资源范围授权。

ID是不透明字符串。时间为带偏移ISO 8601，业务时区Asia/Shanghai，区间为`[startTime,endTime)`；URL查询须用URLSearchParams编码，尤其避免`+08:00`中的加号被解码为空格。分页page从1开始，size默认20、最大100；排序固定并带id作为并列排序键。

HTTP：400参数错误、401未认证、403无权、404资源不存在、409状态/占用冲突、503依赖不可用。响应示例：

```json
{"code":"SEAT_UNAVAILABLE","message":"该时段座位已不可用，请重新查询","data":null}
```

code是机器判断依据，message用于人读，不按中文文案识别业务。404/403采用统一存在性隐藏策略，防止枚举他人预约。错误码及响应头追踪ID待正式契约评审。

### 2.2 六个核心接口

| 方法和路径 | 输入 | data与规则 |
| --- | --- | --- |
| GET /api/m1/reservation-options | 无 | maxDurationHours=4（可配置）、hourStep=1、timeZone；增加policyVersion；可预约范围待定 |
| GET /api/m1/seats | roomId,startTime,endTime,hasSocket?,page,size | `{items,total,page,size}`；按seatNo、seatId稳定排序；查询结果不是锁定承诺 |
| POST /api/m1/reservations | seatId,startTime,endTime；建议Idempotency-Key请求头 | HTTP201+ReservationView；重复成功返回同一资源；锁内最终校验 |
| GET /api/m1/reservations/mine | page,size,status? | 分页ReservationView；仅本人；startTime降序、id降序；包含历史，不默认隐藏终态 |
| GET /api/m1/reservations/{id} | 路径id | ReservationView；本人查询；作为新增详情能力，不改变原六项前端草案 |
| POST /api/m1/reservations/{id}/cancel | 无业务体 | 最新ReservationView；重复本人取消返回当前结果；其他不可取消状态409 |

前端计划中的教室列表`GET /api/platform/spaces/rooms`属于D2，本方案保留其候选路径，不代D2承诺实现。

SeatView：`seatId,seatNo,roomId,roomName,hasSocket,available,unavailableReason`；可附加`buildingName,socketType`。示例原因：OUTSIDE_OPEN_HOURS、ROOM_RESTRICTED、SEAT_RESERVED、SPACE_DISABLED，不透露其他预约人。建议返回满足静态筛选的所有座位及可用性；total必须与同一筛选一致。D2失败时返回503，不将依赖失败伪装成无座位。

ReservationView：`id,seatId,seatNo,roomId,roomName,buildingName,startTime,endTime,status,canCancel,canCheckIn`；详情可附加`createdAt,checkedInAt,cancelledAt,cancelReason,policyVersion`。操作标志按当前状态计算，仅供UI提示，写操作重新授权和校验。

```json
{
  "code": "OK",
  "message": "success",
  "data": {
    "id": "reservation-001",
    "seatId": "seat-001",
    "seatNo": "A01",
    "roomId": "room-001",
    "roomName": "自习室A",
    "buildingName": "教学楼1",
    "startTime": "2026-11-02T09:00:00+08:00",
    "endTime": "2026-11-02T11:00:00+08:00",
    "status": "RESERVED",
    "canCancel": true,
    "canCheckIn": false
  }
}
```

示例日期仅演示格式。创建请求不接受客户端的available、status、userId作为权威字段。

### 2.3 规则建议与未定项

| 议题 | 个人候选 | 边界 |
| --- | --- | --- |
| 时间校验 | 开始严格晚于当前时间、起止整点、正时长、上限默认4小时 | 与当前提交校验方向一致；时钟以服务端为准 |
| 跨日 | 首版不开放跨日，与当前同日输入对齐 | 个人范围建议，不是任务书禁止跨日 |
| 预约提前范围/限次 | 不凭空添加天数、次数限制 | 由组内确定，保留规则扩展 |
| 同用户重叠 | 待定；数据模型预留user guard | 未确认前不能声称已禁止跨教室重叠 |
| 取消 | 建议startTime之前允许，已取消重复返回成功 | 截止点及已签到取消须确认 |
| 签到 | 建议窗口[start,start+15min) | 正好截止时NO_SHOW胜出；是否提前签到待定 |
| 规则变更 | 新预约用新版本；既有预约保留创建版本 | 紧急规则变更另行明确，不静默追溯 |

### 2.4 幂等与结果未知

建议创建必须带Idempotency-Key，由新增M1适配器生成，不增加现有组件的业务payload字段。key代表一次逻辑提交：重试保持相同key，新意图使用新key；同用户/操作/key不同请求摘要返回409 IDEMPOTENCY_KEY_REUSED。

后端将幂等记录和预约写入同一事务；并发同key先等待/受控返回处理中，绝不再次创建。成功重放返回原预约ID；明确拒绝表示没有提交该次创建。已提交后的响应丢失仍属于成功结果可重放。key留存期限、浏览器刷新后的恢复策略需确认，过期后不能承诺永久去重。

现有组件没有主动同key重试UI，因此首轮继续使用“查看我的预约确认”。后续可增加本人操作结果查询`GET /api/m1/reservation-requests/{key}`：SUCCEEDED附预约ID，REJECTED附错误码，PROCESSING提示等待；没有记录不能在请求仍可能到达时被解释为确定失败。该查询是扩展建议，不是现有前端依赖。

## 3. D2和跨模块占用：M1需要什么

### 3.1 D2输入能力（路径需D2确认）

建议讨论`POST /api/platform/internal/spaces/query`，请求包含roomIds或seatIds、startTime/endTime和可信调用上下文；返回座位到教室映射、显示名称、院系范围、静态启用状态、开放区间、hasSocket/socketType、spaceVersion及observedAt。具体批量上限和授权委托方式待确认；不能让任意调用者伪造目标用户。

M1仅缓存展示信息和版本，不另建权威空间台账。D2管理静态空间，M1管理动态占用。查询和提交之间D2可能变更：远程调用在长事务外，提交前重新验证；跨服务原子性仍需版本令牌/变更事件/补偿协议。仅记录spaceVersion并不能锁住D2，这是明确残余风险。

### 3.2 来源占用建议采用“来源集合整体替换”

```http
PUT /api/m1/internal/occupancies/{sourceModule}/{sourceId}
```

```json
{
  "sourceVersion": 3,
  "desiredState": "ACTIVE",
  "items": [
    {"sourceItemId":"item-1","roomId":"room-001","seatId":null,
     "startTime":"2026-11-02T09:00:00+08:00","endTime":"2026-11-02T13:00:00+08:00"}
  ],
  "reason": "M2_APPROVED"
}
```

同一sourceId可有多个资源/时段，用非空sourceItemId区分；一个请求原子替换整个集合，不含糊地把单个时段当成整笔业务。RELEASED请求用更高版本、items=[]释放该来源全部项；单项释放通过更高版本替换剩余集合。service身份必须绑定sourceModule。

响应：`sourceModule,sourceId,appliedVersion,state,items`。同版本同摘要重放成功，同版本不同摘要409；低版本409 STALE_SOURCE_VERSION。释放保留来源头的版本墓碑，防止迟到ACTIVE复活。GET同路径返回当前状态和版本，用于超时对账。不存在返回404，含义仅是“当前无记录”，不是证明远端调用从未成功。

M3无预计结束时间：建议允许endTime=null表示正无穷，仅授权维修来源可用；SQL冲突条件为`existing.start < requested.end AND (existing.end IS NULL OR existing.end > requested.start)`，两侧无穷端点需专门处理。若团队统一有限维修时间，则去掉该能力。

Q05冲突政策没有共识：M2与个人预约冲突可提议409拒绝；M3紧急维修可能需作废未开始预约、通知已签到人。二者均不能现在定案。接口预留409 OCCUPANCY_CONFLICT和影响摘要（只对授权服务），未选定政策前不实施自动取消。多个来源可同时保留，解除一项不解除其他来源。

跨服务补偿：调用方保存待同步业务、稳定sourceVersion和重试任务；M1只负责自己的事务与对账结果。不将一次HTTP超时当作审批/维修已同步。取消/驳回也须发送更新后的目标状态。版本必须由来源业务单调产生，而非每次网络重试递增。

## 4. 数据模型：逻辑设计，非可直接执行DDL

统一建议：内部ID用应用生成的不透明字符串；时间以UTC写入MySQL DATETIME(6)，连接时区固定UTC，HTTP输出带偏移；业务日期按Asia/Shanghai计算。枚举用VARCHAR并由校验/约束控制。外部user/room/seat ID只存引用，不跨数据库建立外键。字段长度、索引执行计划和迁移版本需编码时结合现有库核验。

| 表（均在campus_m1） | 关键字段 | 约束与用途 |
| --- | --- | --- |
| reservation | id,user_id,seat_id,room_id,start_at,end_at,status,policy_version,space_version,created_at,updated_at,checked_in_at,cancelled_at,cancel_reason | 主键id；end>start；索引(user_id,start_at,id)、(seat_id,start_at,end_at)、(status,start_at) |
| reservation_snapshot | reservation_id,seat_no,room_name,building_name | reservation_id唯一且本地外键；历史空间改名/删除仍可展示；也可作为reservation列以简化首版 |
| reservation_policy | version,max_duration_hours,hour_step,time_zone,cancel_policy,checkin_policy,effective_at,created_by | version主键，版本不可原地覆盖；活跃版本选择须唯一且确定 |
| occupancy_source | id,source_module,source_id,applied_version,state,payload_hash,updated_at | UNIQUE(source_module,source_id)；释放头不删除，用于乱序拦截 |
| occupancy_item | id,source_header_id,source_item_id,room_id,seat_id,start_at,end_at,state | UNIQUE(source_header_id,source_item_id)，两列非空；索引(room_id,state,start_at,end_at)；seat_id为空表示整教室 |
| room_guard | room_id | 主键room_id；每次影响教室可用性的写入锁同一行 |
| user_guard（条件启用） | user_id | 如果禁止用户跨教室重叠，则用于串行化同用户的创建 |
| idempotency_record | principal_id,operation,idempotency_key,request_hash,resource_id,result_code,result_ref,created_at,expires_at | UNIQUE(principal_id,operation,idempotency_key)，均非空；与业务事务原子提交 |
| reservation_transition | id,reservation_id,from_status,to_status,reason,actor_id,occurred_at,trace_id | 记录状态变化，支撑历史口径、纠错与审计；索引(reservation_id,occurred_at) |
| room_checkin_code | id,room_id,business_date,code_version,code_verifier,valid_from,valid_until | UNIQUE(room_id,business_date,code_version)；同日只一个有效版本由事务保证 |
| checkin_record | reservation_id,checked_in_at,code_version,trace_id | reservation_id唯一；重复签到不产生第二条 |
| violation_record | id,reservation_id,type,occurred_at,correction_status,correction_reason | UNIQUE(reservation_id,type)；纠错留痕，不抹去原事件 |
| scheduled_task | id,reservation_id,task_type,due_at,state,lease_until,attempts,next_retry_at | UNIQUE(reservation_id,task_type)；扫描索引(state,next_retry_at)；到期领取及过期租约恢复 |
| outbox_event | event_id,event_type,aggregate_id,payload,state,attempts,next_retry_at,created_at | event_id唯一；预约变更与事件同事务；消费者按event_id去重 |

占用表只保存每个来源的当前项，旧版本事实通过状态日志/审计保留。不要使用含NULL的唯一索引来保证来源项唯一：MySQL允许多个NULL，故source_item_id始终非空。M1预约可映射为sourceModule=M1、sourceId=预约ID、sourceItemId=PRIMARY，由M1本地事务同时维护，不通过HTTP调用自己。

### 4.1 关系与不变量

- 一条预约拥有一个M1占用来源；有效状态RESERVED/CHECKED_IN对应有效占用，取消/违约释放，完成后保留历史但不阻挡未来时段。
- 一个M2/M3业务对应一个来源头和多个当前占用项；源版本约束在头上，不以每个版本新增ACTIVE行避免旧版本仍占用。
- 一个预约最多一次签到、一次同类型违约；每类提醒/到期任务有独立唯一任务键。
- 不提供单独修改reservation而不更新occupancy的写路径；创建、取消、违约、完成均由同一领域服务封装事务。
- 不能仅用普通唯一索引防时间区间重叠；必须使用统一锁协议，所有占用写入口都遵守。

### 4.2 创建事务候选流程

1. 验证认证与参数，取得D2空间快照和规则版本；远程依赖失败则明确拒绝，尚未开启写事务。
2. 开启事务并占用幂等键；重复成功返回原资源，同key不同摘要拒绝。
3. 如启用用户重叠限制先锁user_guard，然后按room_id排序锁room_guard；guard不存在时先安全插入再锁，不能对不存在行的锁定效果作假设。
4. 锁内检查当前状态和所有相关有效占用。普通区间冲突为old.start<new.end且old.end>new.start；首尾相接允许。
5. 写reservation、展示快照、M1来源/占用项、状态日志、提醒任务、outbox和幂等结果，一并提交。
6. 提交后响应。即使响应丢失也能按原key查回；事务提交前明确拒绝才允许前端definitive=true。

所有事务遵循同一锁序：幂等/命令去重→可选user guard→排序后的room guard→来源头及预约行。涉及多个资源时锁旧集合和新集合的并集；先读来源旧版本，再获取guard并锁来源头，若版本变化则回滚重试，避免锁外读旧集合造成漏锁。批量操作限制项数，死锁/锁超时做有限重试。

本方案首版牺牲教室内写入并行度换取可验证性，不承诺高吞吐。D2变化竞态仍需第3节协议解决，本地行锁不覆盖远端空间数据库。

## 5. 签到、通知及管理接口候选

| 能力 | 候选路径与输入 | 结果/边界 |
| --- | --- | --- |
| 签到 | POST /api/m1/reservations/{id}/check-in，body={code} | ReservationView；本人、对应教室/日期、有效窗口；重复成功返回现态 |
| 教室码显示 | GET /api/m1/internal/rooms/{id}/check-in-code?date=... | 专用设备身份/管理权限；学生不能线上获取明文码；禁止缓存和日志明文 |
| 我的违约 | GET /api/m1/violations/mine?page=1&size=20 | 本人分页记录；纠错能力另与管理/审计确认 |
| 管理预约查询 | GET /api/m1/admin/reservations?roomId=...&from=...&to=... | 管理资源范围内分页，个人字段最小化 |
| 管理规则 | GET /api/m1/admin/reservation-policy；PUT同路径，含expectedVersion和新规则 | 版本冲突409；规则变更审计，不追溯静默改旧预约 |
| 统计 | GET /api/m1/admin/statistics?roomId=...&from=...&to=... | 预约/取消/违约数量、签到预约小时；不将签到时长称真实在座时间 |

签到码每日按教室业务日期生成，码验证材料可用服务端密钥HMAC，低熵码须限流、防枚举。仅验证材料不能恢复明文，若屏幕需要展示应采用受控签名/派生或加密存储方案；最终方案需D1评审，密钥只从外部配置引用。午夜/跨日码归属首版随“不跨日”范围简化，不能直接扩展后仍沿用未定义语义。

预约状态：RESERVED→CHECKED_IN→COMPLETED；RESERVED→CANCELLED或NO_SHOW。NO_SHOW表示任务书要求的未签到自动取消并违约，与前端现有标签对齐；历史再次预约新建记录，不复活旧记录。签到和NO_SHOW在同一room guard下重新校验时间/状态，截止竞争只产生一个结果。

三项持久化任务分别是开始前15分钟提醒、开始后10分钟未签到提醒、开始后15分钟NO_SHOW。任务扫描支持重启补跑，执行前重查状态；已过时提醒不倒序补发，优先确认签到/截止事实。预约创建距离开始不足15分钟时，建议即时产生首次提醒而非丢失任务，此策略待确认。任务领取、租约和重试保证至少一次执行，业务唯一键保证不重复违约。

### 5.1 D3最小契约与数据模型（campus_platform）

建议内部`POST /api/platform/internal/notifications`接收`eventId,recipientId,templateCode,variables,businessType,businessId`，服务认证，202只表示持久接收；M1 outbox按同eventId重试。业务跳转由类型和ID映射内部路由，不接收任意可执行URL。

用户侧候选：GET /api/platform/notifications（分页）、GET /api/platform/notifications/{id}、GET /api/platform/notifications/unread-count、POST /api/platform/notifications/{id}/read。用户隔离；重复标已读成功，不重置最初readAt。权限被撤销或业务删除，通知仍可读但跳转给出无权限/不存在提示。

D3表：notification(id,event_id,recipient_id,template_code,template_version,business_type,business_id,content_snapshot,created_at,read_at)，唯一(event_id,recipient_id,template_code)；notification_delivery(notification_id,channel,status,attempts,next_retry_at,last_error_code,provider_message_id)，唯一(notification_id,channel)；notification_template(code,version,allowed_variables,content)，唯一(code,version)。多渠道扩展时区分接收、发送成功和阅读；联系信息来自D1授权接口，不由M1复制用户通讯录。真实短信/邮件/站内渠道与保留期限未定，站内写入不能冒充外部触达。

统计暂优先输出可证明的事实。利用率分母需要D2历史开放容量并扣除限制区间并集，缺资料返回不可计算及原因，不返回假0。违约率建议同开始时间区间、且已过签到截止的应签到预约为分母，取消排除口径须确认。更正记录保留审计链路。

## 6. 差异登记：不修改既有文件

| 编号 | 现状/潜在冲突 | 个人处理建议 | 后续影响范围（本次均不改） |
| --- | --- | --- | --- |
| C01 | 两个列表组件要求数组，HTTP草案要求分页 | 新增M1 API适配器抽取items；完整分页仍需新增控件和参数传递，不可静默截断 | M1前端适配器、Index.vue、MyReservations.vue |
| C02 | shared/api.js丢失status/code，仅抛普通Error | 可选A：共同评审后给Error附属性，兼容原message；可选B：M1新增专用请求适配器保留结构信息，避免先改公共文件 | 公共修改非唯一选择，不能称“必须修改api.js”；B需避免重复认证逻辑漂移 |
| C03 | 现有创建payload没有幂等字段或请求上下文 | 在适配器维护一次逻辑操作的key并放请求头；现有payload无需改变；刷新恢复/主动重试需另补设计 | 新增M1适配器；完整恢复交互未来可能需改reservation.js |
| C04 | 页面尚未动态读取后端规则、翻页或取消 | 后端先保留前端草案形状；后续前端增量接入，不假称现有页面支持 | Index.vue及相关组件，经前端确认 |
| C05 | 前端草案字段未列buildingName但实际组件读取 | 在摘要增加可空buildingName，D2提供则保存快照 | 后端增量字段兼容已有代码 |
| C06 | 原规划中的占用接口尚为提案，不是正式标准 | 本文具体化成来源集合PUT+版本墓碑；sourceItemId必填，集合原子替换 | M2/M3确认后再写contracts和ADR；不得静默当成既定契约 |
| C07 | 同日UI不支持跨日；任务书未据此禁止跨日 | 建议首轮限制同日；若组内要求跨日，需要同时扩展UI、码日期及时间规则 | M1前后端，待定政策 |
| C08 | dev登录不提供正式生产认证能力 | 定义M1所需身份端口；开发替身只用于明确标记的测试 | D1正式方案与M1接入，不假定现有dev token可上线 |
| C09 | D2未提供正式批量/版本契约 | 本文只表达所需能力和候选路径；版本竞态单独评审 | D2与contracts，不擅改空间归属 |
| C10 | M3维修可能冲突已预约/已签到用户 | 记录冲突策略缺口，不自动强制取消或裁决优先级 | M1/M2/M3 ADR，人工决定 |

以上只有C01的完整翻页、C04的缺失交互等要求后续实际增加前端能力；其他问题优先通过新适配器或兼容性新增字段解决。本次不改公共请求库，不改原规划内容，不修改正式契约。

## 7. 对原第10节Q01—Q09的逐项回答

| 原议题 | 本文给出的个人方案 | 仍需沟通的最小问题 |
| --- | --- | --- |
| Q01身份权限 | 第2.1节可信身份上下文与服务身份绑定 | D1验证机制、权限和管理范围的准确字段 |
| Q02空间 | 第3.1节批量空间事实、版本和开放日历 | D2是否支持版本校验/变更通知，分页聚合语义 |
| Q03预约政策 | 第2.3节默认4小时、整点、首轮同日 | 提前范围、限次、同用户重叠是否限制 |
| Q04取消/签到 | 无体取消、开始前允许；签到[start,start+15min) | 截止边界、是否提前签到和跨日码归属 |
| Q05跨模块冲突 | 第3.2节可识别冲突，不擅自处理既有预约 | M2是否拒绝；M3如何迁移/取消并通知 |
| Q06来源和补偿 | 来源头唯一、集合替换、单调版本、释放墓碑 | 多资源粒度、无限维修、版本产生和调用方补偿责任 |
| Q07通知 | 第5.1节outbox→D3接收、去重、投递记录 | 真实渠道、联系方式来源、模板和保留周期 |
| Q08运营/伦理 | 状态日志、纠错留痕、可计算指标 | 利用率分母与违约率口径、隐私和保留政策 |
| Q09工程 | 沿用现有服务/JDBC/Flyway；新迁移不改旧V1 | 分支规则、CI/部署窗口和Java21/MySQL测试环境；本文不决定 |

## 8. 从提案到实现的最小切片与验收

1. 先评审第1—2节：用现有前端payload核对接口；为D1/D2定义端口和明确标记的开发替身，不混同真实联调。
2. 落地预约、规则、占用来源/项、guard、幂等及状态日志的新迁移；先实现查询→预约→mine→取消。使用真实MySQL验证并发，不用内存库替代锁行为。
3. 加入M2/M3占用集合更新及超时对账；确认冲突政策后才接业务状态写回。
4. 加签到/任务/outbox/D3，最后补运营统计和管理能力。

需证明的行为（尚未执行，不是通过报告）：

- 当前createBooking请求体可直接匹配后端；返回id与mine同一资源，buildingName缺失时允许为空。
- 两个列表均经适配得到数组；超过一页必须能访问其余数据，不能只演示第一页。
- 同座位重叠创建并发仅一次成功；相邻区间均成功；来源占用与创建竞争遵守相同锁协议。
- 同key同请求只产生一条预约；不同请求409；提交成功但响应丢失后同key能恢复原结果。
- 取消与NO_SHOW竞争只发生一条最终迁移；签到截止边界可用可控时钟验证。
- M2/M3重叠来源单独释放不误解除其他来源；较低版本、释放后迟到ACTIVE被拒绝；多项替换失败整体回滚。
- D2故障为503，权限不足拒绝；他人预约/通知不可读；无权访问不暴露个人数据。
- 服务重启后提醒可恢复、违约仅一次；通知接收去重与渠道重试不相互冒充。
- Flyway空库可重放、旧库可升级；状态历史支持纠错及指标口径；跨服务版本竞态需要专项验证。

本提案可用于个人后端设计和带着具体字段沟通。未经确认的业务选择不作为上线验收前提；正式编码前将选定方案收敛到OpenAPI、ADR和迁移评审中，本文保留为个人初稿。
