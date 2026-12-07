resource "aws_iam_role" "ecs_sse" {
  name               = "openjudge-ecs-sse"
  assume_role_policy = data.aws_iam_policy_document.ecs_assume.json
}

resource "aws_iam_role_policy" "ecs_sse_database" {
  name = "openjudge-sse-read-database-secret"
  role = aws_iam_role.ecs_sse.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect   = "Allow"
        Action   = ["secretsmanager:GetSecretValue"]
        Resource = aws_db_instance.postgres.master_user_secret[0].secret_arn
      },
      {
        Effect   = "Allow"
        Action   = ["cloudwatch:PutMetricData"]
        Resource = "*"
        Condition = {
          StringEquals = { "cloudwatch:namespace" = "OpenJudge" }
        }
      }
    ]
  })
}

resource "aws_ecs_task_definition" "sse" {
  family                   = "openjudge-sse"
  network_mode             = "awsvpc"
  requires_compatibilities = ["FARGATE"]
  cpu                      = 256
  memory                   = 512
  execution_role_arn       = aws_iam_role.ecs_execution.arn
  task_role_arn            = aws_iam_role.ecs_sse.arn

  runtime_platform {
    cpu_architecture        = "ARM64"
    operating_system_family = "LINUX"
  }

  container_definitions = jsonencode([{
    name    = "openjudge-sse"
    image   = "${aws_ecr_repository.coughoverflow.repository_url}:${local.image_tag}"
    command = ["uvicorn", "app.sse:app", "--host", "0.0.0.0", "--port", "8080"]
    portMappings = [{
      containerPort = 8080
      hostPort      = 8080
    }]
    environment = [
      { name = "DB_SECRET_ARN", value = aws_db_instance.postgres.master_user_secret[0].secret_arn },
      { name = "DB_HOST", value = aws_db_instance.postgres.address },
      { name = "DB_PORT", value = tostring(aws_db_instance.postgres.port) },
      { name = "DB_NAME", value = local.database_name },
      { name = "AWS_REGION", value = "ap-southeast-2" },
      { name = "SSE_METRICS_ENABLED", value = "true" }
    ]
    secrets = [{
      name      = "SECRET_KEY"
      valueFrom = aws_secretsmanager_secret.app_secret.arn
    }]
    logConfiguration = {
      logDriver = "awslogs"
      options = {
        awslogs-group         = aws_cloudwatch_log_group.logs.name
        awslogs-region        = "ap-southeast-2"
        awslogs-stream-prefix = "ecs-sse"
      }
    }
  }])

  depends_on = [terraform_data.image_push, aws_iam_role_policy.ecs_sse_database]
}

resource "aws_ecs_service" "sse" {
  name            = "openjudge-sse"
  cluster         = aws_ecs_cluster.coughoverflow.id
  task_definition = aws_ecs_task_definition.sse.arn
  desired_count   = 2
  launch_type     = "FARGATE"

  network_configuration {
    subnets          = data.aws_subnets.public.ids
    security_groups  = [aws_security_group.ecs_sg.id]
    assign_public_ip = true
  }

  load_balancer {
    target_group_arn = aws_lb_target_group.openjudge_sse.arn
    container_name   = "openjudge-sse"
    container_port   = 8080
  }

  depends_on = [aws_lb_listener_rule.openjudge_sse]
}
