# What acc and prod share: Terraform state, the image registry, GitHub's login
# and the roles that do not belong to one environment.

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
    key          = "shared.tfstate"
    region       = "eu-north-1"
    encrypt      = true
    use_lockfile = true
  }
}

provider "aws" {
  region              = local.region
  allowed_account_ids = [var.account_id]
}

locals {
  region = "eu-north-1"
  github = "token.actions.githubusercontent.com"

  tags = {
    Name        = "mini-lambda-shared"
    project     = "lambda-learning"
    app         = "mini-lambda"
    environment = "shared"
  }
}

resource "aws_s3_bucket" "state" {
  bucket = var.state_bucket_name
  tags   = local.tags
}

resource "aws_s3_bucket_versioning" "state" {
  bucket = aws_s3_bucket.state.bucket

  versioning_configuration {
    status = "Enabled"
  }
}

resource "aws_s3_bucket_public_access_block" "state" {
  bucket                  = aws_s3_bucket.state.bucket
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_ecr_repository" "service" {
  name                 = "mini-lambda"
  image_tag_mutability = "IMMUTABLE"
  # Every image can be built again, so teardown may delete them.
  force_delete = true
  tags         = local.tags
}

resource "aws_ecr_lifecycle_policy" "service" {
  repository = aws_ecr_repository.service.name
  policy = jsonencode({
    rules = [{
      rulePriority = 1
      description  = "Keep the last 20 images"
      selection    = { tagStatus = "any", countType = "imageCountMoreThan", countNumber = 20 }
      action       = { type = "expire" }
    }]
  })
}

# An account can have only one provider for GitHub. If another project starts to
# use this one, remove it from this state before destroying the stack.
resource "aws_iam_openid_connect_provider" "github" {
  url            = "https://${local.github}"
  client_id_list = ["sts.amazonaws.com"]
  tags           = local.tags
}
