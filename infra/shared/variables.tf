variable "account_id" {
  description = "AWS account ID. Kept out of the repository, which is public."
  type        = string
}

variable "state_bucket_name" {
  description = "Globally unique name for the Terraform state bucket, starting with mini-lambda."
  type        = string
}

variable "agent_principal_arn" {
  description = "The IAM user that may use the agent's read-only role."
  type        = string
}

variable "github_subject" {
  description = "Start of the OIDC subject for this repository, with its immutable IDs."
  type        = string
  default     = "repo:umitkavala@3861934/mini-lambda@1510278845"
}

output "build_role_arn" {
  value = aws_iam_role.build.arn
}

output "agent_role_arn" {
  value = aws_iam_role.agent.arn
}
