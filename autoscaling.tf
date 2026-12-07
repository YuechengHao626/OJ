# Web requests are mostly database and queue I/O; scale on requests per target.
resource "aws_appautoscaling_target" "flask_scaling_target" {
  min_capacity       = 1
  max_capacity       = 4
  resource_id        = "service/${aws_ecs_cluster.coughoverflow.name}/${aws_ecs_service.coughoverflow.name}"
  scalable_dimension = "ecs:service:DesiredCount"
  service_namespace  = "ecs"
}

resource "aws_appautoscaling_policy" "flask_requests_scale" {
  name               = "openjudge-web-requests"
  policy_type        = "TargetTrackingScaling"
  resource_id        = aws_appautoscaling_target.flask_scaling_target.resource_id
  scalable_dimension = "ecs:service:DesiredCount"
  service_namespace  = "ecs"

  target_tracking_scaling_policy_configuration {
    target_value       = 100
    scale_out_cooldown = 30
    scale_in_cooldown  = 300

    predefined_metric_specification {
      predefined_metric_type = "ALBRequestCountPerTarget"
      resource_label         = "${aws_lb.openjudge.arn_suffix}/${aws_lb_target_group.openjudge_web.arn_suffix}"
    }
  }
}

# CPU is a safety signal; queue wait is the primary judge scaling signal.
resource "aws_appautoscaling_target" "celery_scaling_target" {
  min_capacity       = 1
  max_capacity       = 8
  resource_id        = "service/${aws_ecs_cluster.coughoverflow.name}/${aws_ecs_service.celery_worker.name}"
  scalable_dimension = "ecs:service:DesiredCount"
  service_namespace  = "ecs"
}

resource "aws_appautoscaling_policy" "celery_backlog_scale" {
  name               = "openjudge-worker-backlog"
  policy_type        = "TargetTrackingScaling"
  resource_id        = aws_appautoscaling_target.celery_scaling_target.resource_id
  scalable_dimension = "ecs:service:DesiredCount"
  service_namespace  = "ecs"

  target_tracking_scaling_policy_configuration {
    target_value       = 10
    scale_out_cooldown = 30
    scale_in_cooldown  = 300

    customized_metric_specification {
      metrics {
        id          = "queue"
        return_data = false
        metric_stat {
          metric {
            metric_name = "ApproximateNumberOfMessagesVisible"
            namespace   = "AWS/SQS"
            dimensions {
              name  = "QueueName"
              value = aws_sqs_queue.celery_queue.name
            }
          }
          stat = "Sum"
        }
      }
      metrics {
        id          = "workers"
        return_data = false
        metric_stat {
          metric {
            metric_name = "RunningTaskCount"
            namespace   = "ECS/ContainerInsights"
            dimensions {
              name  = "ClusterName"
              value = aws_ecs_cluster.coughoverflow.name
            }
            dimensions {
              name  = "ServiceName"
              value = aws_ecs_service.celery_worker.name
            }
          }
          stat = "Average"
        }
      }
      metrics {
        id          = "backlog"
        expression  = "queue / workers"
        return_data = true
      }
    }
  }
}

resource "aws_appautoscaling_policy" "celery_cpu_scale" {
  name               = "celery-cpu-policy"
  policy_type        = "TargetTrackingScaling"
  resource_id        = aws_appautoscaling_target.celery_scaling_target.resource_id
  scalable_dimension = "ecs:service:DesiredCount"
  service_namespace  = "ecs"

  target_tracking_scaling_policy_configuration {
    target_value       = 70
    scale_out_cooldown = 30
    scale_in_cooldown  = 300
    predefined_metric_specification {
      predefined_metric_type = "ECSServiceAverageCPUUtilization"
    }
  }
}

# Each SSE task reports its active connection count once per minute.
resource "aws_appautoscaling_target" "sse_scaling_target" {
  min_capacity       = 2
  max_capacity       = 4
  resource_id        = "service/${aws_ecs_cluster.coughoverflow.name}/${aws_ecs_service.sse.name}"
  scalable_dimension = "ecs:service:DesiredCount"
  service_namespace  = "ecs"
}

resource "aws_appautoscaling_policy" "sse_connections_scale" {
  name               = "openjudge-sse-connections"
  policy_type        = "TargetTrackingScaling"
  resource_id        = aws_appautoscaling_target.sse_scaling_target.resource_id
  scalable_dimension = "ecs:service:DesiredCount"
  service_namespace  = "ecs"

  target_tracking_scaling_policy_configuration {
    target_value       = 400
    scale_out_cooldown = 30
    scale_in_cooldown  = 300

    customized_metric_specification {
      metric_name = "ActiveSSEConnections"
      namespace   = "OpenJudge"
      statistic   = "Average"
      unit        = "Count"
      dimensions {
        name  = "ServiceName"
        value = aws_ecs_service.sse.name
      }
    }
  }
}
