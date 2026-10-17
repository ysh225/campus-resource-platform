# 六人开发约定
成员1：M1 后端、占用契约和通知；成员2：M1 前端、公共组件；成员3：M2 后端、空间和迁移规范；成员4：M2 前端、CI/Compose；成员5：M3 后端、认证和审计；成员6：M3 前端、集成测试。
每名成员从最新 main 创建 feat/m1-seat-search 等短期任务分支，分批提交并提 PR，不用长期模块分支延迟集成。
main 设置分支保护：禁止直接推送和强推，至少一个非作者批准，backend/frontend/integration 三项检查通过；这些 GitHub 设置需要仓库管理员操作，本骨架没有替你设置。
公共路由、依赖、common、Compose、流水线和 contracts 由相关方评审；不要每人建立一套请求封装或认证方案。
每服务独立 Flyway 历史，V1 已占用，后续 V2__description.sql 起；同服务并行迁移须在 PR 合并前协调版本。已执行脚本不可重写。
本地开发各用自己的 MySQL；共享测试环境由单条串行部署任务管理，部署期间暂停集成验收。真实测试/生产流水线尚未接入。
接口使用 /api/{platform|m1|m2|m3}/ 前缀，JSON {code,message,data}，时间为带偏移 ISO 8601，业务时间按 Asia/Shanghai、时段使用 [start,end)，分页 page 从1开始、size 默认20上限100。后续实现须落实参数校验。
身份来源必须可信；当前 dev bearer 仅用于 platform 的 /me，尚未接入其他服务。不得在此基础上直接发布有敏感数据的业务 API。
