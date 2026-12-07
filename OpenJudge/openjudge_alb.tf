resource "aws_lb" "openjudge" {
  name               = "openjudge-alb"
  internal           = false
  load_balancer_type = "application"
  subnets            = data.aws_subnets.public.ids
  security_groups    = [aws_security_group.alb_sg.id]
}

resource "aws_lb_target_group" "openjudge_web" {
  name                 = "openjudge-web-tg"
  port                 = 8080
  protocol             = "HTTP"
  vpc_id               = data.aws_vpc.default.id
  target_type          = "ip"
  deregistration_delay = 30

  health_check {
    path                = "/api/v1/health"
    protocol            = "HTTP"
    port                = "8080"
    interval            = 10
    timeout             = 5
    healthy_threshold   = 2
    unhealthy_threshold = 2
  }
}

resource "aws_lb_target_group" "openjudge_sse" {
  name                 = "openjudge-push-tg"
  port                 = 8080
  protocol             = "HTTP"
  vpc_id               = data.aws_vpc.default.id
  target_type          = "ip"
  deregistration_delay = 30

  health_check {
    path                = "/health"
    protocol            = "HTTP"
    port                = "8080"
    interval            = 10
    timeout             = 5
    healthy_threshold   = 2
    unhealthy_threshold = 2
  }
}

resource "aws_lb_listener" "openjudge" {
  load_balancer_arn = aws_lb.openjudge.arn
  port              = 80
  protocol          = "HTTP"

  default_action {
    type             = "forward"
    target_group_arn = aws_lb_target_group.openjudge_web.arn
  }
}

resource "aws_lb_listener_rule" "openjudge_sse" {
  listener_arn = aws_lb_listener.openjudge.arn
  priority     = 10

  action {
    type             = "forward"
    target_group_arn = aws_lb_target_group.openjudge_sse.arn
  }

  condition {
    path_pattern {
      values = ["/api/submission/events"]
    }
  }
}
