# OpenJudge

OpenJudge 是面向教学和自主学习的在线判题平台。学生可以查看所有测试用例，对比预期输出与实际输出，并根据逐项反馈改进解法。当前 MVP 仅支持 Python 代码提交。

## 在线体验

**访问地址：**[AWS 悉尼区域的 OpenJudge](http://openjudge-alb-327777848.ap-southeast-2.elb.amazonaws.com/)

体验账号：`CSSE6400` / `qimojiayou`

选择题目后，提交从标准输入读取数据、向标准输出打印答案的 Python 代码。判题完成后，页面会自动显示结果，无需手动刷新。目前使用的是 ALB 的 HTTP 地址；`openjudge` 是负载均衡器名称，不是自定义域名。

## 系统架构

```mermaid
flowchart LR
    Browser[浏览器] --> ALB[应用负载均衡器]
    ALB --> Web[Flask Web / API]
    ALB --> SSE[异步 SSE 服务]
    Web --> RDS[(私有 PostgreSQL RDS)]
    Web --> SQS[SQS 队列]
    SQS --> Worker[Celery 判题 Worker]
    Worker --> RDS
    SSE --> RDS
    SSE --> Browser
```

Flask 服务负责页面、API 和身份认证。用户提交代码后，Web 服务先写入状态为 `pending` 的记录，再通过 Celery 把判题任务送入 SQS，随后返回 HTTP 201 和提交 ID。独立的 Worker 运行测试用例并保存判题结果。异步 SSE 服务通过 PostgreSQL 通知和定期核对把结果推送给浏览器；API 也保留了结果查询接口。

三个 ECS Fargate 服务分别扩容：

| 服务 | 扩容指标 | 配置范围 |
| --- | --- | --- |
| Flask Web | ALB 每个目标的请求量，目标为每分钟约 100 次 | 1–4 个任务 |
| Celery 判题 Worker | SQS 可见消息数除以运行中的 Worker 数，目标为每个 Worker 积压约 10 条；70% CPU 使用率是辅助指标 | 1–8 个任务 |
| 异步 SSE | 活跃连接数，目标为每个任务约 400 条 | 2–4 个任务 |

Web 服务用请求量近似反映数据库和队列 I/O 压力；判题服务主要根据队列积压和 CPU 压力扩容。PostgreSQL 实例不开放公网访问，仅允许 ECS 任务安全组连接。

## 仓库结构

```text
OpenJudge/
├── app/                 Flask 应用、判题任务和异步 SSE 服务
├── test/                API 测试和 k6 压测场景
├── autoscaling.tf       Web、Worker 和 SSE 的独立扩容策略
├── main.tf              AWS 配置、ECS 集群、Web 服务和镜像构建
├── celery.tf            判题 Worker 服务
├── sse.tf               结果推送服务
├── openjudge_alb.tf     公网 ALB 和路由
├── rds.tf               私有 PostgreSQL 数据库
├── sqs.tf               判题队列
├── deploy.sh            Terraform 部署脚本
└── dockerfile           共用的应用镜像
```

## 部署到 AWS

Terraform 配置使用 **AWS `ap-southeast-2`（悉尼）**，并从本地 `OpenJudge/aws-login-config` 读取名为 `openjudge` 的 AWS CLI 配置。该凭据配置文件不会提交到 Git；请为自己的 AWS 账号创建此文件，并确保 AWS CLI 也能使用同一配置。部署过程会用 Docker 构建 ARM64 镜像并推送到 ECR。需要准备 AWS CLI、Docker 和 Terraform。执行前请检查资源配置和预估费用。

```bash
cd OpenJudge
terraform init
terraform plan
terraform apply
cat api.txt
```

也可以使用 `deploy.sh`，它会执行初始化和 `terraform apply -auto-approve`。Terraform 会创建 ALB、三个 ECS 服务、ECR、SQS、私有 RDS、IAM、Secrets Manager，以及 CloudWatch 指标和日志。目前 ALB 使用 80 端口提供 HTTP 服务。

## 使用判题系统

解法从 `stdin` 读取输入，并把答案打印到 `stdout`。例如，题目 1 要求判断整数的奇偶性：

```python
n = int(input())
print('even' if n % 2 == 0 else 'odd')
```

学生可以看到题目和测试用例。判题完成后，页面展示总判定和各测试用例的反馈。浏览器通过 SSE 接收完成通知，不需要手动刷新。

## 测试与性能验证

`OpenJudge/test/` 包含 API 认证、参数验证和判题集成测试。当前的突发提交场景在 [`k6_1000_burst.js`](OpenJudge/test/k6_1000_burst.js)；[压测报告](OpenJudge/test/results/k6_1000_2026-12-07.md)和[脱敏汇总](OpenJudge/test/results/k6_1000_2026-12-07.json)记录了 **2026 年 12 月 7 日**在 AWS 悉尼区域的测试。

k6 先创建并登录 1000 个独立账号，再让每人向题目 1 提交一次正确代码。所有提交请求在 **415 毫秒内启动**。脚本先检查 HTTP 201 和提交 ID，之后每 10 秒查询一次判题结果。账号准备过程不计入提交接口耗时。本次没有测试线上 1000 条同时建立的 SSE 连接。

| 指标 | 实测结果 |
| --- | ---: |
| 提交成功 / 最终判题为 `ok` | **均为 1000/1000** |
| 丢失的迭代 | **0** |
| 提交接口响应时间 | **平均 2.53 秒；p95 为 4.35 秒** |
| 从提交到查询到结果 | **平均 3 分 36 秒；p95 为 5 分 50 秒** |
| 全程 HTTP 请求 | **24,013 次**；包含账号准备、提交和结果轮询，整体平均 **43.2 req/s** |
| 失败的 HTTP 请求 | **4/24,013**；后续查询恢复，所有提交最终完成 |

为了接住瞬时流量，测试前将 Web 预热至 4 个任务。判题 Worker 从 1 个任务起步，在 SQS 积压告警触发后自动扩至 8 个；告警约在提交开始 **4 分 55 秒后**触发。测试结束时队列已清空。上述判题完成时间包含最多约 10 秒的轮询等待。

在自己控制的部署上重跑测试时，指定地址和测试账号使用的临时密码：

```bash
cd OpenJudge
k6 run -e BASE_URL=http://YOUR_ALB_ADDRESS -e TEST_PASSWORD=YOUR_TEST_PASSWORD test/k6_1000_burst.js
```

## 当前范围

OpenJudge 是教学用途的 MVP，目前仅支持 Python，线上 ALB 使用 HTTP。系统实现了身份认证与请求参数验证，但判题执行没有针对不可信代码的独立沙箱。
