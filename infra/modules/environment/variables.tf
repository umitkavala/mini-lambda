variable "environment" {
  description = "acc or prod. Part of every name and tag."
  type        = string
}

variable "account_id" {
  description = "AWS account ID. Kept out of the repository, which is public."
  type        = string
}

variable "vpc_cidr" {
  type = string
}

variable "stops_at_night" {
  description = "Stop the server every night, and let a deploy start it again."
  type        = bool
}

variable "allows_tunnel" {
  description = "Let the pipeline open a tunnel to the service for end-to-end tests."
  type        = bool
}

variable "github_subject" {
  description = "Start of the OIDC subject for this repository, with its immutable IDs."
  type        = string
  default     = "repo:umitkavala@3861934/mini-lambda@1510278845"
}

variable "ami" {
  description = "Amazon Linux 2023 for ARM. Changing it replaces the server."
  type        = string
  default     = "ami-0d628283fcb247ed1" # al2023-ami-2023.12.20261219.0-kernel-6.18-arm64
}

output "deploy_role_arn" {
  value = aws_iam_role.this["deploy"].arn
}

output "instance_id" {
  value = aws_instance.server.id
}
