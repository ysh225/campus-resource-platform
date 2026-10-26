# M1-FE-01 查询状态验证

## M1-FE-02 预约前端增量

实现：Index.vue 增加楼栋/教室标签、必选教室、座位确认区和模块内“我的预约”视图切换；SeatList.vue 提供选择事件；reservation.js 处理提交和结果不确定保护；MyReservations.vue 展示真实预约摘要及列表加载/失败/空结果。不修改公共路由。

适配入口（前端内部约定，不是正式 HTTP 契约）：rooms 为包含 id/name/buildingName 的教室数组；loadSeats(criteria) 返回座位数组；createBooking({seatId,startTime,endTime}) 返回至少带 id 的预约摘要；loadMyReservations() 返回当前用户预约数组。只有确定服务端未创建预约的错误才能设置 definitive=true；其他错误按结果待确认处理并阻止本次页面会话继续创建，需核实后处理，未实现幂等结果核对与安全解锁。

验证命令：`node --test src/modules/m1/seatQuery.test.js src/modules/m1/reservation.test.js`，7/7 通过；默认请求封装测试 2/2 通过，生产构建通过。新测试验证不可用座位拒绝选择、唯一 seatId/时段快照、在途重复提交、确定拒绝及不确定结果。

破坏验证：临时移除 reservation.js 的 submit 中 uncertain 拦截，结果不确定测试失败（实际创建调用 2 次，预期 1 次），退出码 1；恢复后预约测试 4/4 通过。

待办：后端正式认证/授权、接口适配与真实数据联调、最长预约时长等服务端配置、我的预约分页/取消、浏览器与键盘验收、公共 CI 测试入口评审。现有路由尚未注入业务数据或适配器，不能完成真实查询与预约。未接入时不展示虚构数据，不声称预约成功。

修改范围：frontend/src/modules/m1/。本记录针对加载、空结果、错误和重试。

实现：Index.vue 负责筛选与查询入口；seatQuery.js 管理请求状态、条件快照和过期响应；components/SeatList.vue 展示状态并发出重试事件。

在 frontend 目录执行：

```powershell
node --test src/modules/m1/seatQuery.test.js
pnpm.cmd test
pnpm.cmd build
```

结果：查询行为测试 3/3 通过；原请求封装测试 2/2 通过；生产构建通过。
新增测试位于模块内以限定修改范围，目前不由默认 pnpm test 自动发现，需执行上面的独立命令。后续测试入口调整需公共文件评审。

破坏验证：临时将 seatQuery.js 中 `if (current === version) state.seats = seats;` 改为无条件赋值。旧响应测试失败，退出码 1，断言显示实际 'old'、预期 'new'，其余两项通过。恢复原实现后，同一组测试 3/3 通过。

待办：正式接口契约和 loadSeats 适配、教室列表、浏览器交互与窄屏验收、CI 纳入模块测试。当前路由未提供 loadSeats，提交有效条件会显示“接口尚未接入”，可按原条件重试；不将未接入视为查询无结果。
