# 校园资源服务平台

初版提供浏览器中的查座、预约和签到。学生通过时段、教室和插座筛选座位；教室管理员在另一个会话中显示当日签到码。学校时区为 Asia/Shanghai。

## 本地启动

需要 Docker Engine 和 Docker Compose v2，首次构建需下载镜像、Maven 依赖和 npm 包。

```sh
cp .env.example .env
# 在 .env 中填写 CAMPUS_DB_PASSWORD 和 CAMPUS_DEMO_PASSWORD
docker compose up --build --wait
```

打开 <http://localhost:18170>。开发账号使用上面的演示密码，`student1` 和 `student2` 是学生，`admin` 是教室管理员。本地模式在空库运行 Flyway，然后加入两间教室和 18 个座位。单次预约默认最多 4 小时，可用 `CAMPUS_SEAT_MAX_HOURS` 设置。已存在的账号保留原密码，重启复用已有数据；`docker compose stop` 暂停服务。

**演示一次签到。** 启动前可在 `.env` 中设置 `CAMPUS_DEMO_INSTANT=2026-12-07T01:00:00Z`，让本地演示停在北京时间 09:00。学生选择 12 月 7 日 09:00–10:00 并确认预约。在另一个浏览器会话中用管理员账号选择同一教室，将屏幕上的码录入学生的预约。刷新后可在本人记录查看签到状态。将该变量留空、重新运行 `docker compose up -d` 可使用实际时间，此时请预订未来的整点，并在开始后 15 分钟内签到。

## 开发和验证

- **后端**使用 Java 21、Maven 3.9 与 PostgreSQL 16。先准备独立、可写的测试数据库并导出 `CAMPUS_TEST_DB_URL`（JDBC URL）、`CAMPUS_TEST_DB_USER`、`CAMPUS_TEST_DB_PASSWORD`，再运行 `mvn -B -f backend/pom.xml verify`。测试向该库写入验证数据。
- **前端**在 `frontend` 目录使用 Node.js 22，执行 `npm ci` 和 `npm run build`。本地开发可运行 `npm run dev`，通过 Vite 代理访问后端。
- **整栈检查**在一次性数据卷上使用上述固定演示时间启动，导出 `CAMPUS_DEMO_PASSWORD`（端口变更时同时导出 `CAMPUS_WEB_PORT`），再运行 `python3 scripts/smoke.py`。检查将创建一条预约并签到。
- **接口健康状态**见 <http://localhost:18170/health>。后端正常配置使用安全会话 Cookie，本地 Compose 选择 `local` 配置并绑定回环地址，供开发与验收使用。

## 项目资料

| 文档 | 内容 |
| --- | --- |
| [需求与验收](docs/requirements.md) | 需求编号、业务规则和当前覆盖范围 |
| [架构设计](docs/architecture.md) | 模块边界、事务与数据归属 |
| [阶段计划](docs/stages.md) | 五个阶段、各组职责和验收条件 |
| [开发协作](CONTRIBUTING.md) · [AGENT.md](AGENT.md) | 维护人、接口交接、评审和提交规则 |
