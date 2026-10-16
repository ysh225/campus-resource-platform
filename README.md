# Campus Resource Service Platform
校园资源服务平台 · 六人团队开发骨架。前端 Vue 3 / Vite；后端 Java 21 / Spring Boot 3.5；MySQL 8 / Flyway；pnpm 10.11。

## 一键启动（建议全员首次使用）
安装并启动 Docker Desktop（Linux 容器，Compose v2），无需本机 Java 或 MySQL。
在仓库根目录 PowerShell 执行：
```powershell
Copy-Item .env.example .env
docker compose up -d --build
python scripts/smoke.py
```
首次构建需要联网拉取镜像和依赖。打开 http://localhost:8080 ，点击“检查四个后端服务”；开发登录 student / student-dev。
后端及数据库完全启动前短暂502属启动等待，smoke 最多重试240秒。若本机3306或8080占用，调整 compose 的数据库映射或 .env 的 WEB_PORT；WEB_PORT 改动后须给 smoke 设置 BASE_URL。
```powershell
$env:BASE_URL='http://localhost:8090'
python scripts/smoke.py
docker compose logs -f
docker compose down
```
数据库卷在 down 后保留；初始化账号脚本仅在新卷首次创建时执行。不要为了迁移清空共享数据库，后续修改使用 Flyway。不要在有用数据的环境运行 down -v。

## 日常源码开发
需要 JDK21、Maven3.9+、Node22、pnpm10.11（`corepack enable` 后 `corepack prepare pnpm@10.11.0 --activate`）。
先 `docker compose up -d mysql`，在 backend 执行 `mvn install -DskipTests`。
四个独立终端分别在 backend/platform-service、m1-service、m2-service、m3-service 执行：
```powershell
mvn spring-boot:run -Dspring-boot.run.profiles=dev
```
端口依次8081/8082/8083/8084。前端在 frontend 执行 `pnpm install --frozen-lockfile` 和 `pnpm dev`，访问 Vite 提示的5173地址。不要同时运行 Compose 的前端和源码前端来混淆联调目标。
验证：`mvn -f backend/pom.xml verify`；frontend 内 `pnpm test`、`pnpm build`。完整容器运行时从根目录执行 `python scripts/smoke.py`。

## 已有与待做
已有：四服务骨架、统一响应、迁移初始化、前端路由/布局/请求封装、仅dev启用的登录链路、M2到M1真实HTTP诊断接口、CI构建/测试/容器集成任务。
待做：三个业务模块、正式认证及跨服务RBAC、空间/通知/审计业务、占用接口和补偿、实际服务器自动部署、生产审批与回滚。此 Compose 仅供本地开发，禁止直接当生产部署配置使用。

## 团队开工
先阅读 AGENTS.md、docs/development.md、docs/adr/0001-bootstrap.md、docs/requirements/baseline.md 和 contracts/。
六人确认架构决策及公共层归属后，各自创建短期任务分支，以PR持续集成。仓库管理员开启main保护与CI必需检查。
骨架尚未自动提交或推送；生成后应由人验收，再创建初始化PR。不得将生成的ADR当作六人已签署的决定。

## 依赖锁定
已生成 frontend/pnpm-lock.yaml，源码安装、Docker 与 CI 使用 pnpm install --frozen-lockfile。
本次本机验证使用内置 Node 24.19.0 / pnpm 11.25.0；项目约定 Node 22 / pnpm 10.11 的验证仍由 CI 或对应开发环境完成。
整合与验证结果见 docs/verification.md。
