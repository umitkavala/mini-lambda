terraform {
  required_version = "~> 1.17.3"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.75"
    }
  }

  # The bucket name comes from -backend-config, see infra/README.md.
  backend "s3" {
    key          = "prod.tfstate"
    region       = "eu-north-1"
    encrypt      = true
    use_lockfile = true
  }
}

provider "aws" {
  region              = "eu-north-1"
  allowed_account_ids = [var.account_id]
}

variable "account_id" {
  description = "AWS account ID. Kept out of the repository, which is public."
  type        = string
}

module "environment" {
  source = "../../modules/environment"

  environment    = "prod"
  account_id     = var.account_id
  vpc_cidr       = "10.41.0.0/16"
  stops_at_night = false
  allows_tunnel  = false
}

output "deploy_role_arn" {
  value = module.environment.deploy_role_arn
}

output "instance_id" {
  value = module.environment.instance_id
}
