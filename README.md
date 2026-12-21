# OpenJudge

OpenJudge 是一款面向教学和自主练习的在线判题平台。学生可以查看全部测试用例，对照预期输出和实际输出定位问题，再根据反馈改进代码。目前仅支持 Python。

## 在线体验

**访问地址：**[OpenJudge](http://openjudge-alb-327777848.ap-southeast-2.elb.amazonaws.com/)

体验账号：`CSSE6400` / `qimojiayou`

选好题目并提交 Python 代码后，判题结果会自动显示在页面上，无需手动刷新。

## 使用方法

提交的程序需从标准输入（`stdin`）读取数据，并将答案输出到标准输出（`stdout`）。例如，题目 1 要求判断整数的奇偶性：

```python
n = int(input())
print('even' if n % 2 == 0 else 'odd')
```

题目及测试用例均对学生公开。判题完成后，页面会展示最终结果和每个测试用例的运行情况。

## 系统架构

```mermaid
sequenceDiagram
    actor Browser as 浏览器
    participant ALB
    participant Web as Flask API
    participant DB as PostgreSQL
    participant SQS
    participant Worker as Celery Worker
    Browser->>ALB: POST /api/v1/judge 提交代码
    ALB->>Web: 转发提交请求
    Web->>DB: 保存 pending 提交记录
    Web->>SQS: 发送判题任务
    Web-->>ALB: HTTP 201 + 提交 ID
    ALB-->>Browser: 返回 pending
    Worker->>SQS: 领取任务
    SQS-->>Worker: 判题任务
    Worker->>Worker: 执行测试用例
    Worker->>DB: 保存判题结果
    Browser->>ALB: GET /api/v1/judge?submission_id=...
    ALB->>Web: 转发结果查询
    Web->>DB: 读取判题结果
    DB-->>Web: 已保存的结果
    Web-->>ALB: HTTP 200 + 结果
    ALB-->>Browser: 返回结果
```

Flask 服务负责页面、API 和身份认证。收到代码后，Web 服务先保存一条 `pending` 状态的提交记录，再通过 Celery 将判题任务发送到 SQS，随后返回 HTTP 201 和提交 ID。独立的 Worker 执行测试用例并保存结果。异步 SSE 服务通过 PostgreSQL 通知接收结果更新，并定期核对数据库状态，将结果推送到浏览器。用户也可以通过 API 查询结果。

三个 ECS Fargate 服务按各自的负载指标独立扩缩容：

| 服务 | 扩容指标 | 配置范围 |
| --- | --- | --- |
| Flask Web | 每个 ALB 目标承接的请求数，目标值为每分钟 100 次 | 1–4 个任务 |
| Celery 判题 Worker | SQS 待处理消息数与运行中 Worker 数的比值，目标值为每个 Worker 10 条；CPU 使用率达到 70% 时也可触发扩容 | 1–8 个任务 |
| 异步 SSE | 活跃连接数，目标值为每个任务 400 条 | 2–4 个任务 |

Web 服务通过请求量反映数据库和队列访问压力；判题服务主要根据队列积压和 CPU 使用率扩容。PostgreSQL 不对公网开放，只接受来自 ECS 任务安全组的连接。

## 仓库结构

```text
OJ/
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

Terraform 使用 **AWS 悉尼区域（`ap-southeast-2`）**，从本地 `aws-login-config` 文件读取名为 `openjudge` 的 AWS 配置。该文件不会提交到 Git；部署前需为自己的 AWS 账号创建配置，并确保 AWS CLI 可以使用。部署还需要 Docker 和 Terraform：Docker 负责构建 ARM64 镜像并推送至 ECR。执行前请检查资源配置和预估费用。

```bash
cd OJ
terraform init
terraform plan
terraform apply
cat api.txt
```

也可以运行 `deploy.sh`，由脚本完成初始化并执行 `terraform apply -auto-approve`。Terraform 会创建 ALB、三个 ECS 服务、ECR、SQS、私有 RDS，以及所需的 IAM、Secrets Manager 和 CloudWatch 资源。目前平台通过 ALB 的 80 端口提供 HTTP 服务。

## 测试与性能验证

`test/` 目录包含 API 认证、参数验证和判题流程的集成测试。千人集中提交的 k6 脚本见 [`k6_1000_burst.js`](test/k6_1000_burst.js)。[压测报告](test/results/k6_1000_2026-12-07.md)和[脱敏汇总](test/results/k6_1000_2026-12-07.json)记录了 **2026 年 12 月 7 日**在 AWS 悉尼区域的测试结果。

k6 创建并登录 1000 个独立账号，让每名用户向题目 1 提交一次正确代码。所有提交请求在 **415 毫秒内发起**。脚本检查接口是否返回 HTTP 201 和提交 ID，随后每 10 秒查询一次判题结果。

| 指标 | 实测结果 |
| --- | ---: |
| 成功接收的提交 / 最终判题为 `ok` | **均为 1000/1000** |
| 未执行的测试迭代 | **0** |
| 提交接口响应时间 | **平均 2.53 秒；p95 为 4.35 秒** |
| 从提交到查询到结果 | **平均 3 分 36 秒；p95 为 5 分 50 秒** |
| 全程 HTTP 请求 | **24,013 次**；包含账号准备、提交和结果查询，整体平均 **43.2 req/s** |
| 失败的 HTTP 请求 | **4/24,013**；后续查询成功，所有提交均完成 |

若要在自己的部署上重跑测试，请指定访问地址和测试账号使用的临时密码：

```bash
cd OJ
k6 run -e BASE_URL=http://YOUR_ALB_ADDRESS -e TEST_PASSWORD=YOUR_TEST_PASSWORD test/k6_1000_burst.js
```

## 当前范围

OpenJudge 目前是教学用途的 MVP，仅支持 Python，线上通过 HTTP 提供服务。系统已实现身份认证和请求参数验证，但判题执行尚未配备隔离不可信代码的独立沙箱。
