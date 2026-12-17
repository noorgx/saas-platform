# One Fargate task definition and service per component, from the services map in main.tf. ALB-fronted
# services get a target group and a listener rule; the worker runs without ingress. Each scales on CPU.

resource "aws_ecs_task_definition" "svc" {
  for_each                 = local.services
  family                   = "${var.name}-${each.key}"
  requires_compatibilities = ["FARGATE"]
  network_mode             = "awsvpc"
  cpu                      = each.value.cpu
  memory                   = each.value.memory
  execution_role_arn       = aws_iam_role.exec.arn
  task_role_arn            = aws_iam_role.task.arn
  container_definitions = jsonencode([{
    name         = each.key
    image        = "${var.registry}/${var.name}-${each.key}:${var.image_tag}"
    essential    = true
    portMappings = each.value.port > 0 ? [{ containerPort = each.value.port }] : []
    environment = [
      { name = "DATABASE_URL", value = "postgres://saas_app@${aws_db_instance.pg.address}:5432/saas" },
      { name = "KAFKA_BROKERS", value = aws_msk_serverless_cluster.bus.bootstrap_brokers_sasl_iam },
      { name = "PORT", value = tostring(each.value.port) },
    ]
    secrets = [{ name = "APP_SECRETS", valueFrom = aws_secretsmanager_secret.app.arn }]
    logConfiguration = {
      logDriver = "awslogs"
      options   = { "awslogs-group" = aws_cloudwatch_log_group.lg.name, "awslogs-region" = var.region, "awslogs-stream-prefix" = each.key }
    }
  }])
}

resource "aws_lb_target_group" "svc" {
  for_each    = { for k, v in local.services : k => v if v.port > 0 && v.path != "" }
  name        = "${var.name}-${each.key}"
  port        = each.value.port
  protocol    = "HTTP"
  vpc_id      = aws_vpc.v.id
  target_type = "ip"
  health_check {
    path    = each.key == "web" ? "/" : "/health"
    matcher = "200"
  }
}

resource "aws_lb_listener" "http" {
  load_balancer_arn = aws_lb.alb.arn
  port              = 80
  protocol          = "HTTP"
  default_action {
    type             = "forward"
    target_group_arn = aws_lb_target_group.svc["web"].arn
  }
}

# Route the APIs to their services; everything else falls through to the web dashboard.
resource "aws_lb_listener_rule" "api" {
  for_each     = { for k, v in local.services : k => v if contains(["ingest", "control-plane"], k) }
  listener_arn = aws_lb_listener.http.arn
  priority     = each.key == "ingest" ? 10 : 20
  action {
    type             = "forward"
    target_group_arn = aws_lb_target_group.svc[each.key].arn
  }
  condition {
    path_pattern { values = [each.value.path] }
  }
}

resource "aws_ecs_service" "svc" {
  for_each        = local.services
  name            = each.key
  cluster         = aws_ecs_cluster.c.id
  task_definition = aws_ecs_task_definition.svc[each.key].arn
  desired_count   = each.value.min
  launch_type     = "FARGATE"
  network_configuration {
    subnets         = aws_subnet.private[*].id
    security_groups = [aws_security_group.svc.id]
  }
  dynamic "load_balancer" {
    for_each = each.value.port > 0 && each.value.path != "" ? [1] : []
    content {
      target_group_arn = aws_lb_target_group.svc[each.key].arn
      container_name   = each.key
      container_port   = each.value.port
    }
  }
}

# Autoscale each service on CPU.
resource "aws_appautoscaling_target" "svc" {
  for_each           = local.services
  max_capacity       = each.value.max
  min_capacity       = each.value.min
  resource_id        = "service/${aws_ecs_cluster.c.name}/${aws_ecs_service.svc[each.key].name}"
  scalable_dimension = "ecs:service:DesiredCount"
  service_namespace  = "ecs"
}
resource "aws_appautoscaling_policy" "cpu" {
  for_each           = local.services
  name               = "${each.key}-cpu"
  policy_type        = "TargetTrackingScaling"
  resource_id        = aws_appautoscaling_target.svc[each.key].resource_id
  scalable_dimension = aws_appautoscaling_target.svc[each.key].scalable_dimension
  service_namespace  = aws_appautoscaling_target.svc[each.key].service_namespace
  target_tracking_scaling_policy_configuration {
    predefined_metric_specification { predefined_metric_type = "ECSServiceAverageCPUUtilization" }
    target_value = 65
  }
}
