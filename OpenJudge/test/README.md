# OpenJudge 测试

此目录包含云部署的 API 检查和 k6 压测场景。线上架构与部署说明见[项目 README](../../README.md)。

## 当前 1000 人压测场景

[`k6_1000_burst.js`](k6_1000_burst.js)先创建并登录独立账号，再让每人提交一次代码。脚本分别统计提交是否被接受、提交接口响应时间，以及每 10 秒查询一次直到判题完成的总耗时。本场景没有建立 1000 条 SSE 连接。

```bash
cd OpenJudge
k6 run -e BASE_URL=http://YOUR_ALB_ADDRESS -e TEST_PASSWORD=YOUR_TEST_PASSWORD test/k6_1000_burst.js
```

可添加 `-e USERS=3` 进行小规模冒烟测试。完整测试会在目标数据库创建 1000 个账号和 1000 条提交。[2026 年 12 月 7 日报告](results/k6_1000_2026-12-07.md)与 [k6 脱敏汇总](results/k6_1000_2026-12-07.json)保存了实测结果。

## API 检查

`test_basic.py`、`test_judge_integration.py` 和 `test_validation.py` 覆盖认证、代码提交、判题结果、用户隔离及参数验证；`auth_helper.py` 提供认证请求工具。这些较早的脚本及 `test.sh` 仍包含已停用的 ALB 地址，运行前需要改成自己的部署地址。仓库中保留这些脚本，并不表示它们在本次 1000 人测试中执行通过。

`k6_performance_test.js` 和 `run_performance_test.sh` 是较早的通用负载测试工具。复现本文记录的同时提交测试请使用 `k6_1000_burst.js`。
