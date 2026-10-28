# 黄浩洋本地部署记录

- 日期：2026-10-28；系统：macOS / Apple Silicon。
- 项目位置：`/Users/nine/Desktop/硕士/软件工程过程管理/final/campus-resource-platform`。
- 来源：`https://github.com/ysh225/campus-resource-platform`，默认分支develop。
- 基线提交：`e5edb282ae65c69dfcc6ffa6dd54ba8ffccf725f`。
- 初始规划分支：`docs/m2-backend-plan`；后续功能点1在`feat/m2-local-identity`开发，提交及推送状态以Git记录为准。
- 初始部署验收：全栈已启动，原后端7项测试及完整smoke通过。后续M2-BE-01已完成，当前顺序功能点1～4均完成：全后端78项，M2在H2/真实MySQL各72项通过；本轮已获用户授权提交推送，接口和验证记录见`backend/m2-service/AGENT.md`第4节。

## 本地配置与操作

本机Git指向未运行的`127.0.0.1:7890`代理，本次克隆仅对当前命令清除代理，不修改全局Git设置。GitHub插件读取不可用，改用实际克隆源码阅读。

已启动Docker Desktop。启动后已有其他项目容器使用8080，本机原有MySQL使用3306；本项目使用前端`127.0.0.1:8090`、容器MySQL宿主机`127.0.0.1:3307`。四个Java后端只在Compose网络内暴露，使用前端代理访问。项目独立Compose网络和数据库卷，未清理其他项目数据。

根目录`.env`从`.env.example`创建并设置`WEB_PORT=8090`；`.env.compose.local.yaml`内容如下。另有`backend/.env.local.Dockerfile`，这些文件均已被`.gitignore`忽略，仅用于当前机器，不纳入提交：

```yaml
services:
  mysql:
    ports: !override
      - "127.0.0.1:3307:3306"
  platform:
    build:
      dockerfile: .env.local.Dockerfile
  m1:
    build:
      dockerfile: .env.local.Dockerfile
  m2:
    build:
      dockerfile: .env.local.Dockerfile
  m3:
    build:
      dockerfile: .env.local.Dockerfile
```

以下命令在仓库根目录执行，必须携带本地覆盖文件，避免将数据库映射回已占用的3306：

```sh
# 启动已有镜像
docker compose -f compose.yaml -f .env.compose.local.yaml up -d

# 代码变化后重新构建
docker compose -f compose.yaml -f .env.compose.local.yaml up -d --build

# 查看状态与日志
docker compose -f compose.yaml -f .env.compose.local.yaml ps
docker compose -f compose.yaml -f .env.compose.local.yaml logs --tail 100 platform m1 m2 m3

# 在完整容器栈中运行冒烟检查
BASE_URL=http://127.0.0.1:8090 python3 scripts/smoke.py

# 停止并移除本项目容器，保留数据库卷
docker compose -f compose.yaml -f .env.compose.local.yaml down
```

若终端仍继承失效的代理，可在受影响命令前加：

```sh
env -u HTTP_PROXY -u HTTPS_PROXY -u ALL_PROXY -u http_proxy -u https_proxy -u all_proxy \
  docker compose -f compose.yaml -f .env.compose.local.yaml up -d --build
```

首次构建发生一次Docker Hub匿名认证请求EOF，清除当前构建命令的代理环境并重试后镜像下载继续。没有为此升级依赖、改Dockerfile或改全局网络配置。

随后正式Dockerfile构建中，Maven下载`spring-boot-autoconfigure:3.5.0`时HTTP响应被截断，四个服务分别下载相同依赖也增加了首轮构建成本。因此创建本地Dockerfile：保持同样的Maven/Java基础镜像、JAR运行方式与非root用户；编译阶段使用BuildKit的`/root/.m2`缓存，一次执行全后端`mvn -B -Dmaven.wagon.http.retryHandler.count=5 verify`，再按SERVICE复制各自JAR。这样重试能复用依赖，同时实际执行现有测试。正式`backend/Dockerfile`未修改，本地覆盖不代表团队CI配置已经变更。

## 验收记录

- [x] Compose构建并启动MySQL、platform、m1、m2、m3、frontend；六容器均Up，MySQL健康。
- [x] `http://127.0.0.1:8090/`与`/m2`均HTTP200；本项为HTTP可达验证，未执行浏览器交互验收。
- [x] 四服务ping返回正确服务身份。
- [x] M2通过真实HTTP调用M1成功。
- [x] dev登录、错误密码拒绝、会话撤销通过。
- [x] 四个数据库均从空库成功应用V1；smoke查询四库Flyway历史通过。
- [x] 本地覆盖构建实际执行全后端现有7项测试并通过：platform ping 1项、dev认证3项、M1/M2/M3各1项，失败/错误/跳过均为0，最终BUILD SUCCESS。

完整smoke输出：

```text
PASS: four services, real M2 -> M1 HTTP, login/revocation and four Flyway histories
```

本次未单独运行前端单元测试；前端容器的pnpm冻结锁文件安装与Vite生产构建通过。开发登录页面为`http://127.0.0.1:8090/login`，仅使用仓库现有dev演示账号，不将它视为正式业务认证。M2入口目前显示占位说明，不能提交真实整室申请。

容器使用Java21/Maven3.9.9、Node22.16.0/pnpm10.11.0，MySQL8.0.42。本地全栈验收只证明骨架可运行；业务申请/审批、正式认证及真实占用尚未实现。正式Dockerfile仍跳过后端测试；本地覆盖构建则执行verify，结果以上方实际记录为准。smoke与现有骨架测试均不能替代未来的业务测试。

## 功能点2部署补充（2026-10-28）

M2本地容器已更新到V3教室迁移，当前本机Compose覆盖开启M2_ROOMS_SEED_ENABLED，仅生成明确的开发教室。正式Compose/Dockerfile未修改。Docker Hub匿名令牌请求曾返回EOF，本机通过被忽略的`backend/.env.rooms.Dockerfile`复用已有JDK21/Maven依赖镜像离线构建，运行层继续使用同版本Java21基础环境；该本机覆盖不属于仓库交付文件。

教室验证命令为`python3 backend/m2-service/scripts/verify_rooms.py --credentials-file .env`。脚本不创建申请；真实数据库测试使用独立的campus_m2_auth_test，空库重放使用campus_m2_rooms_fresh_test，均与campus_m2业务库隔离。临时隔离运行网络/容器在验证结束后清理，8090对应的本地M2保持运行。

## 顺序功能点3、4本地验收（2026-10-28）

新增V4流程和申请结构，业务库V3升级V4与独立空库重放V1～V4通过。当前本机M2开启M2_WORKFLOW_SEED_ENABLED并通过本机环境提供M2_WORKFLOW_FINAL_APPROVER_PASSWORD，新增独立终审开发账号及两级流程；所有真实密码仍在被忽略、权限600的.env中。前端未修改。

验证命令为`python3 backend/m2-service/scripts/verify_submission.py --credentials-file .env`，每次会保留一条用途带“[M2开发验证]”标记的本地测试申请。M2可以提交并返回完整待审批回执，尚无申请列表/详情或实际审批/撤销API。实现完成后曾保留本地改动，后续按用户授权提交推送到feat/m2-application-submission；具体状态以Git记录为准。
