variable "name" {
  type = string
}

variable "instance_type" {
  type    = string
  default = "t3.micro"
}

variable "cluster_name" {
  description = "ECS cluster the instance registers with."
  type        = string
}

variable "instance_profile_name" {
  type = string
}

variable "ingress_ports" {
  description = "Ports open to the internet."
  type        = list(number)
  default     = [80]
}
