resource "aws_ecs_cluster" "this" {
  name = var.name
}

resource "aws_ecs_task_definition" "this" {
  family                   = var.name
  network_mode             = "bridge"
  requires_compatibilities = ["EC2"]

  container_definitions = jsonencode([{
    name      = var.container_name
    image     = var.image
    memory    = var.memory
    essential = true
    portMappings = [{
      containerPort = 80
      hostPort      = var.host_port
    }]
  }])
}

resource "aws_ecs_service" "this" {
  name            = var.name
  cluster         = aws_ecs_cluster.this.id
  task_definition = aws_ecs_task_definition.this.arn
  desired_count   = 1
  launch_type     = "EC2"

  # Stop-start for new task definitions is handled.
  deployment_minimum_healthy_percent = 0
  deployment_maximum_percent         = 100

  deployment_circuit_breaker {
    enable   = true
    rollback = true
  }

  # Ignore changes to task_definition so that new task definitions are deployed only when the service is updated.
  lifecycle {
    ignore_changes = [task_definition]
  }
}
