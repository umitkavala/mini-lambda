# infra/README.md explains every permission. test/infra/iam_test.go lists them
# again, so a change here fails until the list is reviewed too.

locals {
  server_arn = aws_instance.server.arn
  ssm_arn    = "arn:aws:ssm:${local.region}:${var.account_id}"
  github     = "token.actions.githubusercontent.com"
  own_session = {
    StringEquals = { "ssm:resourceTag/aws:ssmmessages:session-id" = "$${aws:userid}" }
  }

  trust = {
    deploy = {
      Action    = "sts:AssumeRoleWithWebIdentity"
      Principal = { Federated = "arn:aws:iam::${var.account_id}:oidc-provider/${local.github}" }
      Condition = {
        StringEquals = {
          "${local.github}:aud" = "sts.amazonaws.com"
          "${local.github}:sub" = "${var.github_subject}:environment:${var.environment}"
        }
      }
    }
    instance = {
      Action    = "sts:AssumeRole"
      Principal = { Service = "ec2.amazonaws.com" }
    }
    scheduler = {
      Action    = "sts:AssumeRole"
      Principal = { Service = "scheduler.amazonaws.com" }
      Condition = { StringEquals = { "aws:SourceAccount" = var.account_id } }
    }
  }

  tunnel_statements = [
    {
      Action   = "ssm:StartSession"
      Resource = "${local.ssm_arn}:document/${local.name}-tunnel"
    },
    {
      Action   = "ssm:StartSession"
      Resource = local.server_arn
      # Without this, AWS also allows its default document: a root shell.
      Condition = { BoolIfExists = { "ssm:SessionDocumentAccessCheck" = "true" } }
    },
    {
      Action    = ["ssm:TerminateSession", "ssmmessages:OpenDataChannel"]
      Resource  = "${local.ssm_arn}:session/*"
      Condition = local.own_session
    },
  ]

  statements = {
    deploy = concat(
      [
        {
          Action   = "ssm:SendCommand"
          Resource = ["${local.ssm_arn}:document/${local.name}-deploy", local.server_arn]
        },
        { Action = "ssm:GetCommandInvocation", Resource = "*" },
      ],
      [for s in local.tunnel_statements : s if var.allows_tunnel],
      [for s in [{ Action = "ec2:StartInstances", Resource = local.server_arn }] : s if var.stops_at_night],
    )
    instance = [
      {
        Action = [
          "ssm:UpdateInstanceInformation",
          "ssmmessages:CreateControlChannel",
          "ssmmessages:CreateDataChannel",
          "ssmmessages:OpenControlChannel",
          "ssmmessages:OpenDataChannel",
          "ec2messages:AcknowledgeMessage",
          "ec2messages:DeleteMessage",
          "ec2messages:FailMessage",
          "ec2messages:GetEndpoint",
          "ec2messages:GetMessages",
          "ec2messages:SendReply",
          "ecr:GetAuthorizationToken",
        ]
        Resource = "*"
      },
      {
        Action   = ["ecr:BatchGetImage", "ecr:GetDownloadUrlForLayer"]
        Resource = "arn:aws:ecr:${local.region}:${var.account_id}:repository/mini-lambda"
      },
      {
        Action   = ["logs:CreateLogStream", "logs:PutLogEvents"]
        Resource = "arn:aws:logs:${local.region}:${var.account_id}:log-group:${local.log_group}:*"
      },
    ]
    scheduler = [
      { Action = "ec2:StopInstances", Resource = local.server_arn },
    ]
  }

  roles = toset(var.stops_at_night ? ["deploy", "instance", "scheduler"] : ["deploy", "instance"])
}

resource "aws_iam_role" "this" {
  for_each = local.roles

  name = "${local.name}-${each.key}"
  tags = local.tags
  assume_role_policy = jsonencode({
    Version   = "2012-10-17"
    Statement = [merge({ Effect = "Allow" }, local.trust[each.key])]
  })
}

resource "aws_iam_role_policy" "this" {
  for_each = local.roles

  name = "${local.name}-${each.key}"
  role = aws_iam_role.this[each.key].name
  policy = jsonencode({
    Version   = "2012-10-17"
    Statement = [for s in local.statements[each.key] : merge({ Effect = "Allow" }, s)]
  })
}

resource "aws_iam_instance_profile" "server" {
  name = "${local.name}-instance"
  role = aws_iam_role.this["instance"].name
  tags = local.tags
}
