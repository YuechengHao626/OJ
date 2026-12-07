resource "aws_security_group" "taskoverflow_database" {
  name        = "taskoverflow_database"
  description = "Allow inbound PostgreSQL traffic"
  vpc_id      = data.aws_vpc.default.id

  ingress {
    from_port       = 5432
    to_port         = 5432
    protocol        = "tcp"
    security_groups = [aws_security_group.ecs_sg.id]
  }

  egress {
    from_port        = 0
    to_port          = 0
    protocol         = "-1"
    cidr_blocks      = ["0.0.0.0/0"]
    ipv6_cidr_blocks = ["::/0"]
  }

  tags = {
    Name = "taskoverflow_database"
  }
}

# RDS 实例（PostgreSQL）
resource "aws_db_instance" "postgres" {
  identifier                  = "taskoverflow-db"
  allocated_storage           = 20
  engine                      = "postgres"
  engine_version              = "17.12"
  instance_class              = "db.t3.micro"
  db_name                     = local.database_name
  username                    = local.database_username
  manage_master_user_password = true
  parameter_group_name        = "default.postgres17"
  skip_final_snapshot         = true
  vpc_security_group_ids      = [aws_security_group.taskoverflow_database.id]
  publicly_accessible         = false

  tags = {
    Name = "taskoverflow_database"
  }
}
