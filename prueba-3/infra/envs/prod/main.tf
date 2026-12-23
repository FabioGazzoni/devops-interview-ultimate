locals {
  name = "${var.project}-${var.environment}"
}

module "ecr" {
  source = "../../modules/ecr"
  name   = local.name
}

module "ecs" {
  source    = "../../modules/ecs"
  name      = local.name
  image     = var.initial_image
  host_port = var.host_port
}

module "iam" {
  source             = "../../modules/iam"
  name               = local.name
  github_repo        = var.github_repo
  ecr_repository_arn = module.ecr.repository_arn
  ecs_cluster_arn    = module.ecs.cluster_arn
  ecs_service_arn    = module.ecs.service_arn
}

module "ec2" {
  source                = "../../modules/ec2"
  name                  = local.name
  instance_type         = var.instance_type
  cluster_name          = module.ecs.cluster_name
  instance_profile_name = module.iam.instance_profile_name
  ingress_ports         = [var.host_port]
}
