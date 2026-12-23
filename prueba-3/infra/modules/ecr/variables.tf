variable "name" {
  type = string
}

variable "images_to_keep" {
  description = "Older images are expired; they also bound how far back a rollback can go."
  type        = number
  default     = 10
}
