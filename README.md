# OpenJudge

OpenJudge is an online judge for teaching and self study. Students can inspect every test case, compare expected and actual output, and improve their Python solutions from detailed feedback. This MVP supports Python submissions.

## Try it

**Live site:** [OpenJudge on AWS Sydney](http://openjudge-alb-327777848.ap-southeast-2.elb.amazonaws.com/)

Demo account: `CSSE6400` / `qimojiayou`

Choose a problem, submit Python code that reads from standard input and writes to standard output, and watch the result appear without refreshing the page. The site currently uses the ALB's HTTP address; `openjudge` is the load balancer name, not a custom domain.

## How it works

```mermaid
flowchart LR
    Browser --> ALB[Application Load Balancer]
    ALB --> Web[Flask Web / API]
    ALB --> SSE[Async SSE service]
    Web --> RDS[(Private PostgreSQL RDS)]
    Web --> SQS[SQS queue]
    SQS --> Worker[Celery judge workers]
    Worker --> RDS
    SSE --> RDS
    SSE --> Browser
```

The Flask service authenticates requests and serves pages and APIs. On submission it writes a `pending` record, sends a task to SQS through Celery, and returns HTTP 201 with a submission ID. A separate worker runs the test cases and stores the verdict. The asynchronous SSE service then pushes the result to the browser; it uses PostgreSQL notifications and periodic reconciliation. Result queries remain available through the API.

The three ECS Fargate services scale independently:

| Service | Scaling signal | Configured range |
| --- | --- | --- |
| Flask Web | ALB requests per target, target 100 requests per minute | 1–4 tasks |
| Celery judge worker | Visible SQS messages divided by running workers, target 10 queued messages per worker; 70% CPU is a secondary signal | 1–8 tasks |
| Async SSE | Active connections, target 400 per task | 2–4 tasks |

The Web policy uses request pressure as a proxy for its database and queue I/O. Judge work scales from queue backlog and CPU pressure. The PostgreSQL instance is private and accepts connections from the ECS task security group.

## Repository layout

```text
OpenJudge/
├── app/                 Flask application, judge tasks, and async SSE service
├── test/                API tests and k6 load scenarios
├── autoscaling.tf       Independent Web, worker, and SSE scaling policies
├── main.tf              AWS provider, ECS cluster, Web service, and image build
├── celery.tf            Judge worker service
├── sse.tf               Push service
├── openjudge_alb.tf     Public ALB and routing
├── rds.tf               Private PostgreSQL database
├── sqs.tf               Judge queue
├── deploy.sh            Terraform deployment wrapper
└── dockerfile           Shared application image
```

## Deploy to AWS

The Terraform configuration targets **AWS `ap-southeast-2` (Sydney)** and uses an AWS CLI profile named `openjudge` from a local `OpenJudge/aws-login-config` file. This credential file is intentionally excluded from Git. Create it for your own AWS account, and make the same profile available to the AWS CLI before deployment. The configuration builds an ARM64 container image with Docker and pushes it to ECR. You need AWS CLI, Docker, and Terraform. Review the resources and estimated charges before applying the configuration.

```bash
cd OpenJudge
terraform init
terraform plan
terraform apply
cat api.txt
```

`deploy.sh` wraps initialization and `terraform apply -auto-approve` if you prefer the one-command path. Terraform creates the ALB, three ECS services, ECR repository, SQS queue, private RDS database, IAM roles, Secrets Manager entries, and CloudWatch metrics and logs. The ALB currently serves HTTP on port 80.

## Use the judge

Solutions read input from `stdin` and print their answer to `stdout`. For example, problem 1 asks whether an integer is odd or even:

```python
n = int(input())
print('even' if n % 2 == 0 else 'odd')
```

The problem and its test cases are visible to students. Each completed submission shows the verdict and per-test feedback. The browser receives completion updates through SSE, so a manual refresh is unnecessary.

## Testing and performance

The `OpenJudge/test/` directory contains API authentication, validation, and judge integration checks. The current burst scenario is [`k6_1000_burst.js`](OpenJudge/test/k6_1000_burst.js); its [run report](OpenJudge/test/results/k6_1000_2026-12-07.md) and [sanitized k6 summary](OpenJudge/test/results/k6_1000_2026-12-07.json) record the AWS Sydney test on **7 December 2026**.

The k6 scenario creates and logs in 1,000 distinct users before measurement. Each user submits one correct solution to problem 1. The requests begin within **415 ms** of one another. k6 checks the HTTP 201 response and submission ID, then queries the result every 10 seconds until it is complete. Account setup is excluded from submission latency. This run did not measure 1,000 simultaneous SSE connections.

| Measure | Observed result |
| --- | ---: |
| Submissions accepted / completed with `ok` | **1,000 / 1,000** for both |
| Dropped iterations | **0** |
| Submit API latency | **2.53 s average; 4.35 s p95** |
| Submission to observed result | **3 min 36 s average; 5 min 50 s p95** |
| All HTTP requests in the run | **24,013**, averaging **43.2 requests/s** across setup, submission, and result polling |
| Failed HTTP requests | **4 / 24,013**; subsequent polling recovered and every submission completed |

Web was prewarmed to four tasks for the burst. The judge worker started at one task and scaled to eight after the SQS backlog alarm fired, about **4 min 55 s** after the burst began. The queue was empty at the end of the run. The 10-second polling interval is included in the observed completion times.

To repeat this test against a deployment you control, provide its URL and a temporary password for the test accounts:

```bash
cd OpenJudge
k6 run -e BASE_URL=http://YOUR_ALB_ADDRESS -e TEST_PASSWORD=YOUR_TEST_PASSWORD test/k6_1000_burst.js
```

## Current scope

OpenJudge is an educational MVP. It supports Python only and uses HTTP on the current ALB endpoint. Authentication and request validation are implemented, but the judge does not provide an isolated sandbox for untrusted submitted code.
