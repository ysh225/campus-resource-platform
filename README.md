# 校园资源服务平台

六人团队共用的项目开发骨架。围绕自习座位预约（M1）、整教室预约审批（M2）、物业报修（M3）三个业务模块，建设身份权限、空间主数据、通知与审计公共层（D）。

仓库：https://github.com/ysh225/campus-resource-platform

## 1. 当前完成情况

已提供：Vue 页面与路由、统一请求封装、四个 Spring Boot 服务、统一响应、Flyway 初始化迁移、仅在 dev 环境启用的开发登录、M2 调用 M1 的真实 HTTP 诊断接口、Compose 与 CI 配置。

尚未实现：三个模块的业务功能、正式认证与跨服务 RBAC、空间/通知/审计业务、业务占用与补偿、测试服务器自动部署、生产审批与回滚。模块页面目前为占位页面。

本次本地验证：前端两项测试、生产构建与开发服务器启动通过。使用 Node 24.19.0 / pnpm 11.25.0；项目约定的 Node 22 / pnpm 10.11 仍待对应环境验证。Docker 全栈构建、四库迁移、四服务启动及完整 smoke 尚未验收。详情见 [验证记录](docs/verification.md)。

## 2. 技术栈与目录

| 部分 | 技术与版本 |
| --- | --- |
| 前端 | Vue 3.5.16、Vue Router 4.5.1、Vite 6.3.5 |
| 后端 | Java 21、Spring Boot 3.5.0、Maven 3.9+ |
| 数据库 | MySQL 8.0（Compose 为 8.0.42）、Flyway |
| 前端工具 | Node 22（CI 为 22.16.0）、pnpm 10.11.0 |
| 本地运行与检查 | Docker Desktop（Linux 容器）、Compose v2、Python 3（smoke 使用标准库） |

```text
backend/
  common/                  后端公共响应等基础代码
  platform-service/        公共层 D：认证、空间、通知、审计
  m1-service/              自习座位预约
  m2-service/              整教室预约审批
  m3-service/              物业报修
frontend/
  src/modules/m1/          M1 页面
  src/modules/m2/          M2 页面
  src/modules/m3/          M3 页面
  src/platform/            公共层页面
  src/shared/              公共请求封装等
  tests/                   前端测试
contracts/                 OpenAPI 与跨服务契约
compose.yaml               本地容器编排
deploy/mysql/              数据库与本地账号初始化
docs/                      需求、决策、开发与验证记录
scripts/smoke.py           完整容器环境冒烟测试
.github/workflows/ci.yml   构建、测试与容器集成检查
AGENTS.md                  AI 与团队协作规则
```

## 3. 六人分工与代码范围

团队由三个两人模块组组成，不设置项目组长；公共决策共同讨论。下表按成员编号分工，实际姓名由团队确认。

| 成员 | 业务职责 | 公共层职责 | 工程职责与主要目录 |
| --- | --- | --- | --- |
| 1（M1后端）王腾飞 | 座位查询与插座筛选、整点预约/取消、签到、提醒时机、超时违约、历史复用与统计；统一管理占用来源 | D3 通知接口、模板、发送记录、去重与失败记录 | M1接口/并发测试；backend/m1-service；platform-service 内 notification |
| 2（M1前端）杨淑涵| 座位查询预约、签到、我的预约、历史复用、统计页面 | D3 通知列表、未读/已读、业务跳转 | 前端公共组件规范与M1交互测试；frontend/src/modules/m1；公共通知页面 |
| 3（M2后端）黄浩洋 | 申请资格、申请/撤销、多级审批与超时处理；调用M1占用并重试/补偿 | D2 楼栋、教室、座位、插座属性、开放时间和管理范围 | MySQL/Flyway规范；backend/m2-service；platform-service 内 space |
| 4（M2前端）施烨 | 教室查询、申请记录、申请与撤销、审批及历史页面 | D2 空间管理页面 | CI/CD、Compose、测试环境部署、生产审批与回滚机制；frontend/src/modules/m2；相关公共页面与部署配置 |
| 5（M3后端）律相如 | 报修、派单、接单、维修记录、超时升级、完工、验收与评价；调用M1限制与解除 | D1 认证/RBAC；D4 操作审计 | 后端权限与工单测试；backend/m3-service；platform-service 内 auth/audit |
| 6（M3前端）窦为嘉 | 报修、维修人员、物业管理员页面 | D1 登录/用户/角色权限页面；D4 审计查询页面 | 组织跨模块端到端测试；frontend/src/modules/m3；相关公共页面与集成测试脚本 |

公共层页面可在 frontend/src/platform 下按职责组织，具体子目录随任务创建。维护负责人不等于独自承担全部工作，各成员仍需完成自己模块的测试、迁移、文档和部署配合，每轮复查工作量。

### 边界与联动规则

- D2 管理空间基础信息；M1 管理动态预约与占用状态，避免各组维护不同的可用状态。
- M2 审批通过后，通过 HTTP 调用 M1 占用对应教室时段；撤销时解除对应申请产生的占用。
- M3 进入维修中后，通过 HTTP 调用 M1 限制预约；验收通过后仅解除对应工单的限制。
- 占用必须记录来源模块、来源业务ID与时段，支持幂等、并发及失败重试/补偿；多个来源并存时不能误恢复。
- 禁止跨服务读写其他数据库或依赖其他业务服务内部类；接口变更由提供方与使用方共同确认并更新 contracts。
- 开始业务实现前，明确已有预约与审批/维修冲突的处理规则、审批超时和工单升级条件等。

## 4. 全员首次获取项目

私有仓库需要管理员在 GitHub Settings → Collaborators 中邀请其他成员，成员接受邀请后才能访问。

初始化骨架 PR 合入 develop 后，首次下载：

```powershell
git clone -b develop https://github.com/ysh225/campus-resource-platform.git
cd campus-resource-platform
```

已经下载的成员，先提交或妥善保存自己的修改，再更新：

```powershell
git switch develop
git pull --ff-only origin develop
```

骨架仍在 chore/bootstrap 等待合并时，可以先在 GitHub 切换到该分支查看代码；全组正式开发以合入 develop 的版本为起点。

## 5. 首次启动：推荐 Docker

先安装并启动 Docker Desktop（Linux 容器、Compose v2）、Git 和 Python 3。容器方式不需要本机安装 Java、Maven、Node 或 MySQL；第一次构建需要联网下载镜像与依赖。

在仓库根目录 PowerShell 执行：

```powershell
docker --version
docker compose version
python --version

# 仅首次创建，保留已有的本机配置
if (-not (Test-Path .env)) { Copy-Item .env.example .env }
docker compose up -d --build
docker compose ps
python scripts/smoke.py
```

浏览器访问 http://localhost:8080 ，首页可检查四个后端服务。开发登录入口为 /login，账号 student，密码 student-dev。此登录只用于 dev 诊断，不是正式认证，也未完成其他服务的授权接入。

首次启动可能短暂出现502，等待数据库与后端就绪；smoke 等待服务最多约240秒，然后检查四服务、真实 M2→M1 HTTP 调用、开发登录/撤销与四个 Flyway 历史。成功时输出以 PASS 开头的结果。

每人需要在自己的开发环境完成一次首次启动检查；完整验收脚本由团队共用，不必每人重复编写。后续通过 CI 持续检查版本。

### 常用操作与端口

```powershell
# 在仓库根目录查看日志、停止或重新启动
docker compose logs -f
docker compose logs --tail 100 platform m1 m2 m3
docker compose down
docker compose up -d
```

- Compose 对外提供前端8080、MySQL3306；四个后端通过前端代理访问，不映射为本机8081～8084。
- 8080占用时，在 .env 中设置 WEB_PORT=8090，再执行 docker compose up -d。浏览器改访问 http://localhost:8090 ，smoke 同时设置 BASE_URL：

```powershell
$env:BASE_URL='http://localhost:8090'
python scripts/smoke.py
# 恢复默认地址时删除本终端的覆盖值
Remove-Item Env:BASE_URL
```

- 3306占用时，协调本机MySQL或修改Compose的宿主机端口映射；源码方式连接时同步配置 DB_URL。
- docker compose down 保留数据库卷；不要对有用数据执行 down -v。
- 初始化数据库账号脚本仅在新卷首次创建时执行，后续结构变更使用 Flyway，不能靠删除共享数据库解决。
- 本地Compose含开发配置，不能直接当作生产部署配置。

## 6. 日常源码开发

需要 JDK21、Maven3.9+、Node22、pnpm10.11.0，以及运行中的 MySQL。建议只用 Compose 启动数据库，其余服务从源码启动。

在仓库根目录执行：

```powershell
if (-not (Test-Path .env)) { Copy-Item .env.example .env }
docker compose up -d mysql
mvn -f backend/pom.xml install -DskipTests
```

最后一条用于构建并安装各模块到本机Maven仓库，不代表测试通过；完整测试见下一节。等MySQL健康后，打开四个独立终端，分别进入下列目录启动：

| 工作目录 | 默认端口 |
| --- | --- |
| backend/platform-service | 8081 |
| backend/m1-service | 8082 |
| backend/m2-service | 8083 |
| backend/m3-service | 8084 |

每个服务终端运行：

```powershell
mvn spring-boot:run "-Dspring-boot.run.profiles=dev"
```

另开终端，在仓库根目录执行：

```powershell
corepack enable
corepack prepare pnpm@10.11.0 --activate
cd frontend
pnpm install --frozen-lockfile
pnpm dev
```

访问终端提示地址，通常为 http://localhost:5173 。Vite将四类 /api 请求转发到8081～8084。需要关闭正在运行的Compose应用服务时，在根目录执行 docker compose stop frontend platform m1 m2 m3，保留MySQL，避免端口和联调目标混淆。

各后端默认数据库配置位于各自 src/main/resources/application.yml；使用非默认数据库时，通过 DB_URL、DB_USER、DB_PASSWORD 等环境变量覆盖。根目录 .env 由Compose读取，直接运行Maven不会自动加载它。

frontend/pnpm-lock.yaml 已纳入版本管理，日常使用 --frozen-lockfile；确需更改依赖时，由相关方评审 package.json 和锁文件，不要删除锁文件来绕过错误。当前 pnpm-workspace.yaml 的 allowBuilds.esbuild 仍含占位文本，需在首次安装验收时确认工具版本与构建脚本策略；安装报错时保留完整输出并作为工程问题处理。

## 7. 测试与验收

```powershell
# 在仓库根目录执行后端测试与校验
mvn -f backend/pom.xml verify

# 前端测试及生产构建
cd frontend
pnpm test
pnpm build
cd ..

# 完整Compose环境运行时执行（包含容器内数据库检查）
python scripts/smoke.py
```

smoke.py 面向完整Compose环境，不能直接作为只启动源码前端的验收命令。自动化测试必须验证真实行为；对关键场景故意破坏实现并记录测试失败证据，恢复后复测。

重点业务场景：并发预约互斥、权限拒绝、审批占用与解除、维修限制与解除、多来源同时存在、重复请求、跨服务失败重试与补偿。

当前CI在PR和推送main时触发 backend/frontend/integration 三项检查；尚未配置推送develop直接触发，也未接入实际服务器自动部署。仓库管理员需要在GitHub另行配置分支保护及必需检查，配置文件本身不等于门禁已经启用。

## 8. 分支与 PR 使用方式

### 分支职责

| 分支 | 用途 | 合并方向 |
| --- | --- | --- |
| main | 经团队验收、可发布的稳定版本 | develop → main，通过发布PR评审 |
| develop | 全组日常开发的集成起点 | 接收各任务分支的PR |
| feat/功能名 | 一项业务功能，例如 feat/m1-seat-search | 任务分支 → develop |
| fix/问题名 | 一项问题修复 | 任务分支 → develop |
| docs/说明名 | 文档任务 | 任务分支 → develop |
| chore/任务名 | 工程与初始化任务，例如 chore/bootstrap | 任务分支 → develop |

本项目采用上述 main/develop 流程。docs/development.md 中原有“从main创建任务分支”的描述尚未同步，日常分支起点按本README的develop约定执行。

### 每项任务的操作步骤

以下命令由成员人工执行，任务示例可替换：

```powershell
# 1. 确认工作区状态，更新集成分支
git status
git switch develop
git pull --ff-only origin develop

# 2. 为这项任务创建短期分支
git switch -c feat/m1-seat-search

# 3. 完成代码、测试和文档后，检查并暂存
git diff
git add .
git diff --cached --stat
git diff --cached --name-only

# 4. 人工验收后提交，消息对应需求编号
git commit -m "feat(M1-01): 实现座位查询与插座筛选"
git push -u origin feat/m1-seat-search
```

提交前确认未包含 .env、密钥、生产用户数据、node_modules、dist、target 或本地缓存。.env.example 只放示例值/占位符，可以提交。以后在同一任务分支继续修改，检查、测试并提交后执行 git push，更新会进入同一个PR。

在GitHub创建PR时，base选择develop，compare选择自己的任务分支。说明需求编号、实现内容、影响范围、测试结果和待办；至少一位非作者成员评审，必需CI通过后由人合并。涉及公共层、跨模块或schema，邀请相关方评审。

合并后返回本地集成分支：

```powershell
git switch develop
git pull --ff-only origin develop
# 然后为下一项任务创建新的分支
```

遇到冲突或 --ff-only 失败时，保留现场，由成员检查并人工处理，不让AI自行合并冲突，不使用强推覆盖他人工作。不直接向main或develop推送日常功能，也不长期积攒整个模块后一次合并。

### 当前骨架与发布流程

1. 骨架已推送到 chore/bootstrap，初始化PR方向为 chore/bootstrap → develop。
2. 评审与检查通过后，由人合入develop，其他成员拉取统一起点。
3. 全栈验收和版本功能达到发布标准后，创建 develop → main 的发布PR。
4. 稳定版本由团队人工标记tag，记录提交SHA和变更；测试环境自动部署、生产人工审批和回滚机制仍需实现，合入main不等于已经部署。

## 9. 开发与 AI 协作约定

- 开始前阅读 [AGENTS.md](AGENTS.md)、[需求基线](docs/requirements/baseline.md)、[架构提案](docs/adr/0001-bootstrap.md) 和 [接口契约](contracts/README.md)。架构与公共层归属需六人共同确认，生成的ADR不代表已签署。
- 任务先给方案、允许修改的目录、约束、需求编号和可验证的验收标准，再实施；每项需求保留实现与测试位置，未完成项显式待办。
- 公共路由、依赖、common、Compose、CI及contracts修改由相关方评审，不重复建立多套认证和请求封装。
- 新业务接口具有后端认证与授权，不能只用前端菜单隐藏代替权限检查。
- 每服务独立Flyway历史；V1已占用，新增迁移从V2起协调编号，不修改已执行脚本。种子数据幂等、与业务数据分离。
- API前缀 /api/{platform|m1|m2|m3}/；响应 {code,message,data}；时间使用带偏移ISO 8601，业务时区Asia/Shanghai，时段[start,end)。分页等业务参数需在实现时校验。
- AI变更由对应成员检查、测试和验收，AI不自动提交、推送或发布；保存有意义的任务与验证记录，Git历史持续记录开发过程。
- 成员4维护交付机制，成员6组织集成场景；所有成员共同提供测试、数据和部署配合。共享测试环境协调部署窗口，避免部署期间误报。
- 开发中持续记录隐私、权限、公平预约与审计访问等工程伦理问题及处理依据，用于个人报告。

## 10. 推荐的开工顺序

1. 人工评审骨架，完成Docker全栈验收，将统一起点合入develop。
2. 六人确认ADR、模块边界、业务冲突规则及公共层职责。
3. 细化需求基线，优先约定认证、空间查询和M1占用接口。
4. 优先交付最小认证/授权和空间数据，各组并行完成一条可测试的业务闭环。
5. 尽早演示 M2审批 → HTTP调用M1 → 座位占用 → 撤销释放，再接入M3及多来源异常场景。
6. 持续完善通知、签到、违约、统计、审计、自动部署、生产审批和回滚；附加业务代理在主功能稳定后安排。
