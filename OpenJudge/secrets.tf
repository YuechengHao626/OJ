resource "random_password" "app_secret" {
  length  = 48
  special = false
}

resource "aws_secretsmanager_secret" "app_secret" {
  name                    = "openjudge-app-secret"
  recovery_window_in_days = 0
}

resource "aws_secretsmanager_secret_version" "app_secret" {
  secret_id     = aws_secretsmanager_secret.app_secret.id
  secret_string = random_password.app_secret.result
}
