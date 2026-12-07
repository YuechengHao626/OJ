resource "aws_ecs_task_definition" "celery_worker" {
  family                   = "celery-worker"
  network_mode             = "awsvpc"
  requires_compatibilities = ["FARGATE"]
  cpu                      = 512
  memory                   = 1024
  execution_role_arn       = aws_iam_role.ecs_execution.arn
  task_role_arn            = aws_iam_role.ecs_task.arn
  runtime_platform {
    cpu_architecture        = "ARM64"
    operating_system_family = "LINUX"
  }

  container_definitions = jsonencode([
    {
      name    = "celery-worker",
      image   = "${aws_ecr_repository.coughoverflow.repository_url}:${local.image_tag}",
      command = ["sh", "-c", "sleep 5 && celery -A app.tasks worker --loglevel=info --concurrency=1"],
      environment = [
        {
          name  = "DB_SECRET_ARN"
          value = aws_db_instance.postgres.master_user_secret[0].secret_arn
        },
        {
          name  = "DB_HOST"
          value = aws_db_instance.postgres.address
        },
        {
          name  = "DB_PORT"
          value = tostring(aws_db_instance.postgres.port)
        },
        {
          name  = "DB_NAME"
          value = local.database_name
        },
        {
          name  = "AWS_REGION"
          value = "ap-southeast-2"
        },
        {
          name  = "DB_POOL_SIZE"
          value = "1"
        },
        {
          name  = "DB_MAX_OVERFLOW"
          value = "0"
        }
      ],
      logConfiguration = {
        logDriver = "awslogs",
        options = {
          awslogs-group         = aws_cloudwatch_log_group.logs.name,
          awslogs-region        = "ap-southeast-2",
          awslogs-stream-prefix = "ecs-worker"
        }
      }
    }
  ])
  depends_on = [terraform_data.image_push, aws_secretsmanager_secret_version.app_secret, aws_iam_role_policy_attachment.ecs_execution, aws_iam_role_policy.ecs_execution_secrets]
}

resource "aws_ecs_service" "celery_worker" {
  name            = "celery-worker"
  cluster         = aws_ecs_cluster.coughoverflow.id
  task_definition = aws_ecs_task_definition.celery_worker.arn
  desired_count   = 1
  launch_type     = "FARGATE"

  network_configuration {
    subnets          = data.aws_subnets.public.ids
    security_groups  = [aws_security_group.ecs_sg.id]
    assign_public_ip = true
  }

  depends_on = [aws_iam_role_policy.ecs_task_access]
}
