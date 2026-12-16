# 校园资源服务平台

学生可以查座、预约、签到和复用预约历史。教室管理员维护空间与座位，运营人员按日期和教室查看预约、签到和违约数据。申请人可以预约整间教室，由院系和场地管理员依次审批。师生可报修教室故障，跟踪派单、维修及验收进度。学校时区为 Asia/Shanghai。

## 本地启动

需要 Docker Engine 和 Docker Compose v2，首次构建需下载镜像、Maven 依赖和 npm 包。正式环境使用独立配置，显式设置 `CAMPUS_PROFILE=prod`，在网关前终止 HTTPS 并使用生产账号和 SMTP。

```sh
cp .env.example .env
# 在 .env 中填写 CAMPUS_DB_PASSWORD
docker compose up --build --wait
```

打开 <http://localhost:18170>。本地演示账号统一使用 `123123` 登录（新建环境可通过 `CAMPUS_DEMO_PASSWORD` 自定义），`student1` 和 `student2` 是学生，`admin` 是教室管理员。本地模式在空库运行 Flyway，再载入教学楼A、教学楼B和图书馆，共 10 间教室、66 个座位。旧演示库原地补全预置场地名称和地址，保留已有预约、审批、工单和自建场地。单次预约默认最多 4 小时。`CAMPUS_SEAT_MAX_HOURS` 提供初始值，系统管理员保存的在线设置优先生效。已存在的账号保留原密码，重启复用已有数据；`docker compose stop` 暂停服务。

**演示一次签到。** 启动前可在 `.env` 中设置 `CAMPUS_DEMO_INSTANT=2026-12-07T01:00:00Z`，让本地演示停在北京时间 09:00。学生选择 12 月 7 日 09:00–10:00 并确认预约。在另一个浏览器会话中用管理员账号选择同一教室，将屏幕上的码录入学生的预约。刷新后可在本人记录查看签到状态。将该变量留空、重新运行 `docker compose up -d` 可使用实际时间，此时请预订未来的整点，并在开始后 15 分钟内签到。

## 开发和验证

- **后端**使用 Java 21、Maven 3.9 与 PostgreSQL 16。先准备独立、可写的测试数据库并导出 `CAMPUS_TEST_DB_URL`（JDBC URL）、`CAMPUS_TEST_DB_USER`、`CAMPUS_TEST_DB_PASSWORD`，再运行 `mvn -B -f backend/pom.xml verify`。测试向该库写入验证数据。
- **前端**在 `frontend` 目录使用 Node.js 22，执行 `npm ci` 和 `npm run build`。本地开发可运行 `npm run dev`，通过 Vite 代理访问本机 18170 端口的网关。网关使用其他地址时，设置 `CAMPUS_API_URL`。
- **整栈检查**在一次性数据卷上使用上述固定演示时间启动，导出 `CAMPUS_DEMO_PASSWORD`（端口变更时同时导出 `CAMPUS_WEB_PORT`），再运行 `python3 scripts/smoke.py`。检查将创建一条预约并签到。随后运行 `python3 scripts/smoke-operations.py` 验证目录维护、授权撤销、运营统计与审计。
- **接口健康状态**见 <http://localhost:18170/health>。后端正常配置使用安全会话 Cookie，本地 Compose 选择 `local` 配置并绑定回环地址，供开发与验收使用。

## 服务部署与诊断

线上交付使用[发布与回滚手册](deploy/online/README.md)。按 Git 提交打包，在独立测试环境验收同一份产物，再按批准的提交号发布。生产首次初始化的账号密码由主机注入，后续升级保留账号和授权。公网入口提供 `/health` 和 `/version.json`，分别用于检查服务状态和核对发布版本。

| Compose 服务 | 运行职责 | 网关入口 |
| --- | --- | --- |
| `seat` | M1 座位目录、个人预约和占用裁决 | `/api/seats`、`/api/reservations`、`/api/manage/*` 等 |
| `approval` | M2 整室申请、两级审批和到期处理 | `/api/room-applications` |
| `repair` | M3 报修、派单、开工与验收 | `/api/repairs` |
| `platform` | 登录会话、角色授权、审计和发送邮件 | `/api/login`、`/api/access/*`、`/api/audit` 等 |

首次整栈启动会先执行 `migrate` 和 `provision`，再启动四个 Java 服务。后者为各服务生成并持久化独立的数据库凭据。网关复用原有地址；`/health` 汇总平台、三个业务服务及其数据库连接状态。浏览器会话和 CSRF 凭据由 Spring Session JDBC 管理。首次从旧版升级后重新登录即可访问原有记录。

已有环境从旧版升级时先备份 PostgreSQL。保留原 Compose 项目名和数据卷，使用 `docker compose up -d --build --remove-orphans --wait` 替换旧 API 容器。契约和数据结构兼容时，可单独更新一个服务，例如 `docker compose up -d --no-deps --build --wait approval`。排查整室占用或维修联动时用 `docker compose logs approval seat repair`，并结合业务单号查看操作审计。详情见[架构设计](docs/architecture.md)。

在带固定 09:00 演示时钟的一次性测试栈中，可以使用下列脚本复核跨服务恢复。两项检查均会暂时影响指定项目的服务，请串行执行；如使用自定义配置文件，增加 `--env-file <文件路径>`。

```sh
python3 scripts/smoke-approval-recovery.py --project campus-ci
python3 scripts/smoke-recovery.py --project campus-ci
```

## 教学楼与教室

学生进入「预约」后默认显示「座位预约」，可按教学楼、日期、时段和插座类型查座。结果按教室分组，每页最多三间，使用翻页按钮查看其余教室。例如选择「教学楼A」，可以在「自习一室」看到地址「教学楼A 2楼 B102」。楼层和房号是独立字段。单座预约、整室申请和物业报修选用同一份教室目录。

在「教室与座位」登记或编辑教室时填写教学楼、楼层和房号。同一栋楼可以有多间教室。登记时填写教室名称和座位号（例如 A01），系统自动分配内部标识。升级会保留已有教室、座位和业务记录的编号；已有自建教室缺少地址时，可从此处补录。早期演示角色按教室和地址显示名称，原授权和审计记录仍可追溯。

## 座位运营和提醒

| 登录账号 | 可以现场验证的操作 |
| --- | --- |
| `student1`、`student2` | 查座、签到、历史复用，直接提交整教室申请并查看进度 |
| `admin` | 查看所辖教室签到码，维护所辖教室的开放日和座位 |
| `ops` | 查看授权范围内教室的预约、签到、取消及违约统计 |
| `sysadmin` | 管理空间和预约时长，创建角色，按全校、院系或教室授权与撤销，查询业务审计 |

在测试邮箱 <http://localhost:18172> 查看寄给 `账号@campus.test` 的邮件，可通过 `CAMPUS_MAILBOX_PORT` 修改端口。后台在预约开始前 15 分钟发出提醒，开始后 10 分钟仍未签到再提醒，满 15 分钟释放座位、通知预约人并记一次违约。固定演示时钟会停在设定时刻，验证这些节点时可调整 `CAMPUS_DEMO_INSTANT` 后运行 `docker compose up -d --wait`，或使用独立测试库运行时间边界测试。

业务数据与待发邮件一起提交；投递记录保存在 `notification_outbox`，可按 `business_key` 和用户名查找。SMTP 失败会退避重试，连续失败 8 次转为 `FAILED`。SMTP 接收成功后若发送进程中断，可能再次投递同一封邮件。开发环境使用 Mailpit；实际邮件服务可通过应用环境变量 `CAMPUS_SMTP_HOST/PORT/USER/PASSWORD/AUTH/TLS` 和 `CAMPUS_MAIL_FROM` 配置，收件地址由 `notification_contact` 维护。

## 教室预约与审批

学生用 `student1` 或 `student2` 登录，在「预约」中切换到「教室预约」。「申请教室」每页直接展示最多三间教室，可按教学楼筛选或翻页。点选教室卡片后可查看开放日与时间。开始时间仅列出尚未到达的开放整点，结束时间最晚可到关闭整点。当天没有可用时段时可改选下一个开放日。填写用室事由后点击「提交申请」。「我的预约」按使用时间倒序展示本人的座位及教室记录，可单独筛选教室预约并展开审批记录。学生可选全校开放或本院系开放的教室。获授「教室申请」的教职工也可在授权范围内提交，例如演示账号 `applicant`。

分别以 `deptreview` 和 `venuereview` 登录独立浏览器会话，进入「预约」中的审批工作台。院系审批人完成初审，再由场地审批人终审。初审通过后仍可个人预约，终审通过后，学生查座时该教室在相交时段已被占用，相邻时段仍开放。终审时重新核对申请人的使用资格。教室已改为其他院系专用、教职工的申请授权被撤销或时段出现重叠预约时，管理员会看到具体原因，申请保留在待终审状态。

两个环节都可填写原因并驳回，申请人可在详情查看 JS 开头的申请单号、审批进度和处理记录。期限取使用开始时间与提交后 `CAMPUS_APPROVAL_TIMEOUT_MINUTES`（默认 1440 分钟）两者中较早者；到期后系统自动撤销，申请人可在测试邮箱查看处理结果。整栈验收可运行 `python3 scripts/smoke-approvals.py`，脚本会创建独立测试教室，验证两级审批、相邻时段、审计和实际收到的终审邮件。

## 物业报修与验收

1. 使用 `student1` 登录，在「物业报修」选择「新建报修」，按教学楼和地址选中故障教室、填写故障并提交。报修人可以查看工单编号和处理记录。
2. 在独立会话以 `dispatcher` 登录，将工单派给 `tech1`。维修员登录后开始维修，整间教室随即停止接受个人预约及新的整室终审。`tech2` 可用于验证改派。
3. 维修员填写完工说明。报修人可填写原因退回维修，也可评分（1–5 分）并通过验收。完工待验收和返修期间教室继续封锁。若同时有两张工单，两张都验收后原本空闲的座位及时间段才会重新开放。
4. 在「我的预约」按教室、座位和时段找到该笔预约。卡片显示「因维修取消」及免记违约提示。展开「预约详情」可查看预约单号（ZW）和关联维修单号（BX）。开工前已签到的预约保留签到结果；已批准的整室时段继续保留。受影响学生、整室申请人和对应场地审批人可在测试邮箱查看通知。
5. 使用 `ops` 在「预约运营」选择日期、教学楼，在目标教室点击「查看座位」，选定座位后点击「查询占用来源」。列表可区分个人预约、整室申请和维修工单。使用 `sysadmin` 打开「操作审计」，选择「维修工单」，输入工单上的短单号（如 `BX-000001`），即可追溯开工、返修、验收和封锁记录。「复制原始记录」可供技术排查。

响应时限从报修算到首次开工，默认 60 分钟；处理时限从开工或退回返修算到本轮完工，默认 1440 分钟。分别通过 `CAMPUS_REPAIR_RESPONSE_MINUTES`、`CAMPUS_REPAIR_RESOLUTION_MINUTES` 配置。到期会记入工单轨迹，并向当时有该教室调度权的账号发邮件；暂时无人负责时会保留待发送的升级，授予权限后自动补发。等待报修人验收期间暂停处理计时。

使用北京时间 09:00 的固定演示时钟、测试数据库、Mailpit 和上文的环境变量，运行 `python3 scripts/smoke-repairs.py`。脚本独立创建教室，验证双工单、评分、免违约、来源查询及四类受影响收件人的邮件。

## 共享测试环境

在配备 Docker Compose v2 和 Python 3 的测试主机上，为本项目准备独立的配置文件、端口和数据库卷。使用 `python3 scripts/deploy-test.py --env-file /path/to/test.env --revision <版本标识>` 部署。脚本串行执行部署，通过网关健康检查后在配置目录写入 `deployment.json`。GitHub 的 `campus-test` 环境使用带 `campus-test` 标签的自托管 runner，变量 `CAMPUS_SHARED_TEST_ENABLED=true` 和 `CAMPUS_TEST_ENV_FILE` 指向的配置文件就绪后，develop 的推送通过构建与整栈检查即触发部署。

## 项目资料

| 文档 | 内容 |
| --- | --- |
| [需求与验收](docs/requirements.md) | 需求编号、业务规则和当前覆盖范围 |
| [架构设计](docs/architecture.md) | 模块边界、事务与数据归属 |
| [阶段计划](docs/stages.md) | 五个阶段、各组职责和验收条件 |
| [开发协作](CONTRIBUTING.md) · [AGENT.md](AGENT.md) | 维护人、接口交接、评审和提交规则 |
