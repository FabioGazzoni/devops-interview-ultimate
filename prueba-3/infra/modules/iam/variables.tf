variable "name" {
  type = string
}

variable "github_repo" {
  description = "Repository allowed to assume the deploy role, as it appears in the OIDC sub claim: owner@owner_id/repo@repo_id."
  type        = string
}

variable "github_branch" {
  description = "Only workflows running on this branch can assume the deploy role."
  type        = string
  default     = "main"
}

variable "ecr_repository_arn" {
  type = string
}

variable "ecs_cluster_arn" {
  type = string
}

variable "ecs_service_arn" {
  type = string
}
