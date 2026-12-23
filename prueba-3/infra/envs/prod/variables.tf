variable "region" {
  type = string
}

variable "project" {
  type = string
}

variable "environment" {
  type = string
}

variable "github_repo" {
  description = "Repository whose workflows can deploy, as it appears in the OIDC sub claim: owner@owner_id/repo@repo_id."
  type        = string
}

variable "instance_type" {
  type = string
}

variable "host_port" {
  type = number
}

variable "initial_image" {
  description = "Image for the first deploy, while the ECR repository is still empty."
  type        = string
}
