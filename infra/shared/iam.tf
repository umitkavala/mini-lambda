# infra/README.md explains every permission. test/infra/iam_test.go lists them
# again, so a change here fails until the list is reviewed too.

# Pushes images, only from the main branch.
resource "aws_iam_role" "build" {
  name = "mini-lambda-build"
  tags = local.tags
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Action    = "sts:AssumeRoleWithWebIdentity"
      Principal = { Federated = "arn:aws:iam::${var.account_id}:oidc-provider/${local.github}" }
      Condition = {
        StringEquals = {
          "${local.github}:aud" = "sts.amazonaws.com"
          "${local.github}:sub" = "${var.github_subject}:ref:refs/heads/main"
        }
      }
    }]
  })
}

resource "aws_iam_role_policy" "build" {
  name = "mini-lambda-build"
  role = aws_iam_role.build.name
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      { Effect = "Allow", Action = "ecr:GetAuthorizationToken", Resource = "*" },
      {
        Effect = "Allow"
        Action = [
          "ecr:BatchCheckLayerAvailability",
          "ecr:BatchGetImage",
          "ecr:CompleteLayerUpload",
          "ecr:InitiateLayerUpload",
          "ecr:PutImage",
          "ecr:UploadLayerPart",
        ]
        Resource = "arn:aws:ecr:${local.region}:${var.account_id}:repository/mini-lambda"
      },
    ]
  })
}

# Reads logs and metrics of both environments, and changes nothing.
resource "aws_iam_role" "agent" {
  name = "mini-lambda-agent-read"
  tags = local.tags
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Action    = "sts:AssumeRole"
      Principal = { AWS = var.agent_principal_arn }
    }]
  })
}

resource "aws_iam_role_policy" "agent" {
  name = "mini-lambda-agent-read"
  role = aws_iam_role.agent.name
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect = "Allow"
        Action = [
          "logs:DescribeLogStreams",
          "logs:FilterLogEvents",
          "logs:GetLogEvents",
          "logs:StartQuery",
        ]
        Resource = "arn:aws:logs:${local.region}:${var.account_id}:log-group:/mini-lambda/*"
      },
      {
        Effect = "Allow"
        Action = [
          "logs:GetQueryResults",
          "cloudwatch:GetMetricData",
          "cloudwatch:GetMetricStatistics",
          "cloudwatch:ListMetrics",
        ]
        Resource = "*"
      },
    ]
  })
}
