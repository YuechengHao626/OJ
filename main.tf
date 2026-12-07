terraform {
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.0"
    }
    random = {
      source  = "hashicorp/random"
      version = "~> 3.0"
    }
  }
}

provider "aws" {
  region              = "ap-southeast-2"
  profile             = "openjudge"
  shared_config_files = ["${path.module}/aws-login-config"]

  default_tags {
    tags = {
      Project    = "OpenJudge"
      Name       = "OpenJudge"
      Automation = "Terraform"
    }
  }
}

locals {
  database_username = "postgres"
  database_name     = "coughoverflow"
  image_fingerprint = sha256(join("", concat(
    [for file in sort(fileset(path.module, "app/**")) : "${file}:${filesha256("${path.module}/${file}")}" if !can(regex("__pycache__|\\.pyc$", file))],
    [for file in ["dockerfile", "pyproject.toml", "run.py"] : "${file}:${filesha256("${path.module}/${file}")}"]
  )))
  image_tag = substr(local.image_fingerprint, 0, 12)
}

data "aws_vpc" "default" {
  default = true
}

data "aws_subnets" "public" {
  filter {
    name   = "vpc-id"
    values = [data.aws_vpc.default.id]
  }
}

# ALB Security Group
resource "aws_security_group" "alb_sg" {
  name        = "alb-sg"
  description = "Allow HTTP from internet"
  vpc_id      = data.aws_vpc.default.id

  ingress {
    from_port   = 80
    to_port     = 80
    protocol    = "tcp"
    cidr_blocks = [var.allowed_http_cidr]
  }

  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }
}

# ECS Task Security Group
resource "aws_security_group" "ecs_sg" {
  name        = "ecs-sg"
  description = "Allow traffic from ALB"
  vpc_id      = data.aws_vpc.default.id

  ingress {
    from_port       = 8080
    to_port         = 8080
    protocol        = "tcp"
    security_groups = [aws_security_group.alb_sg.id]
  }

  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }
}



resource "aws_ecs_cluster" "coughoverflow" {
  name = "coughoverflow"

  setting {
    name  = "containerInsights"
    value = "enabled"
  }
}

resource "aws_ecr_repository" "coughoverflow" {
  name = "coughoverflow"
}

resource "terraform_data" "image_push" {
  triggers_replace = [local.image_fingerprint]
  depends_on       = [aws_ecr_repository.coughoverflow]

  provisioner "local-exec" {
    command = <<-EOT
      set -e
      aws ecr get-login-password --region ap-southeast-2 | docker login --username AWS --password-stdin ${split("/", aws_ecr_repository.coughoverflow.repository_url)[0]}
      docker build -f dockerfile -t ${aws_ecr_repository.coughoverflow.repository_url}:${local.image_tag} .
      docker push ${aws_ecr_repository.coughoverflow.repository_url}:${local.image_tag}
    EOT
  }
}

resource "aws_cloudwatch_log_group" "logs" {
  name              = "/ecs/coughoverflow"
  retention_in_days = 7
}

resource "aws_ecs_task_definition" "coughoverflow" {
  family                   = "coughoverflow"
  network_mode             = "awsvpc"
  requires_compatibilities = ["FARGATE"]
  cpu                      = 1024
  memory                   = 2048
  execution_role_arn       = aws_iam_role.ecs_execution.arn
  task_role_arn            = aws_iam_role.ecs_task.arn
  runtime_platform {
    cpu_architecture        = "ARM64"
    operating_system_family = "LINUX"
  }

  container_definitions = jsonencode([
    {
      name  = "coughoverflow",
      image = "${aws_ecr_repository.coughoverflow.repository_url}:${local.image_tag}",
      portMappings = [
        {
          containerPort = 8080,
          hostPort      = 8080
        }
      ],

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
          value = "3"
        },
        {
          name  = "DB_MAX_OVERFLOW"
          value = "1"
        }
      ],
      secrets = [{
        name      = "SECRET_KEY"
        valueFrom = aws_secretsmanager_secret.app_secret.arn
      }],

      logConfiguration = {
        logDriver = "awslogs",
        options = {
          awslogs-group         = aws_cloudwatch_log_group.logs.name,
          awslogs-region        = "ap-southeast-2",
          awslogs-stream-prefix = "ecs"
        }
      }
    }
  ])
  depends_on = [terraform_data.image_push, aws_secretsmanager_secret_version.app_secret, aws_iam_role_policy_attachment.ecs_execution, aws_iam_role_policy.ecs_execution_secrets]
}

resource "aws_ecs_service" "coughoverflow" {
  name            = "coughoverflow"
  cluster         = aws_ecs_cluster.coughoverflow.id
  task_definition = aws_ecs_task_definition.coughoverflow.arn
  desired_count   = 1
  launch_type     = "FARGATE"

  network_configuration {
    subnets          = data.aws_subnets.public.ids
    security_groups  = [aws_security_group.ecs_sg.id]
    assign_public_ip = true
  }

  load_balancer {
    target_group_arn = aws_lb_target_group.openjudge_web.arn
    container_name   = "coughoverflow"
    container_port   = 8080
  }

  depends_on = [aws_lb_listener.openjudge, aws_iam_role_policy.ecs_task_access]
}

# 输出 ALB DNS 名称写入 api.txt
resource "local_file" "api_url" {
  content         = "http://${aws_lb.openjudge.dns_name}"
  filename        = "./api.txt"
  file_permission = "0644"
}
