output "url" {
  value = "http://${module.ec2.public_dns}:${var.host_port}"
}

output "ecr_repository_url" {
  value = module.ecr.repository_url
}

output "ecr_repository_name" {
  value = module.ecr.repository_name
}

output "github_role_arn" {
  value = module.iam.github_role_arn
}

output "ecs_cluster" {
  value = module.ecs.cluster_name
}

output "ecs_service" {
  value = module.ecs.service_name
}

output "ecs_task_family" {
  value = module.ecs.task_family
}

output "ecs_container_name" {
  value = module.ecs.container_name
}
