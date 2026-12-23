variable "name" {
  description = "Used for the cluster, the task definition family and the service."
  type        = string
}

variable "container_name" {
  type    = string
  default = "nginx"
}

variable "image" {
  description = "Image for the first deploy only; the pipeline deploys later ones."
  type        = string
}

variable "host_port" {
  type    = number
  default = 80
}

variable "memory" {
  description = "Hard memory limit of the container, in MiB."
  type        = number
  default     = 128
}
