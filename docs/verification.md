# 整合验证记录（2026-10-17）

- 目标 D:\Projects\campus-resource-platform，实际写入、读取、删除临时文件成功。
- 从指定来源导入 68 个文件；初次复制除合并的 .gitignore 外，67 个文件 SHA256 全部一致。随后更新依赖锁定配置和验证文档。
- 保留现有 .git，HEAD 保持 1b2a865e4d74e72d817cd05aacbb94721cc232ea；未提交或推送。
- 使用内置 Node 24.19.0 / pnpm 11.25.0 下载依赖并生成锁文件。安装提示跳过 esbuild 脚本并返回非零，但随后实际 Vite 生产构建成功；项目约定 Node 22 / pnpm 10.11 环境仍待 CI 验证。
- 前端测试 2 项通过。临时移除 401 清理令牌行为后，对应测试失败；已恢复原文件并复测。
- 生产构建通过，转换 32 个模块；产物、依赖和缓存已忽略。Docker、CI 与 README 已切换 frozen-lockfile。
- Vite 在 http://127.0.0.1:5173 启动，首页和 /src/main.js 均返回 HTTP 200。
- 6 个 Maven POM XML、OpenAPI JSON、smoke Python 语法检查通过；git diff --check 通过。
- PATH 及已检查的常见安装目录未发现 Java、Maven、Docker；后端编译、数据库迁移、四服务启动及完整 smoke 未执行，不能视为全栈启动验收通过。
- 完整验收需安装并启动 Docker Desktop，再按 README 执行 docker compose up -d --build 和 python scripts/smoke.py。
