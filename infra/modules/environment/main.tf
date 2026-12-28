terraform {
  required_providers {
    aws = {
      source = "hashicorp/aws"
    }
  }
}

locals {
  region     = "eu-north-1"
  zone       = "eu-north-1a"
  name       = "mini-lambda-${var.environment}"
  log_group  = "/mini-lambda/${var.environment}/service"
  registry   = "${var.account_id}.dkr.ecr.${local.region}.amazonaws.com"
  repository = "${local.registry}/mini-lambda"

  tags = {
    Name        = local.name
    project     = "lambda-learning"
    app         = "mini-lambda"
    environment = var.environment
  }
}

resource "aws_cloudwatch_log_group" "service" {
  name              = local.log_group
  retention_in_days = 30
  tags              = local.tags
}

resource "aws_instance" "server" {
  ami                         = var.ami
  instance_type               = "t4g.micro"
  subnet_id                   = aws_subnet.public.id
  vpc_security_group_ids      = [aws_security_group.server.id]
  associate_public_ip_address = true
  iam_instance_profile        = aws_iam_instance_profile.server.name

  # A changed boot script needs a new server. The data disk is kept.
  user_data                   = file("${path.module}/boot.sh")
  user_data_replace_on_change = true

  metadata_options {
    http_endpoint               = "enabled"
    http_tokens                 = "required"
    http_put_response_hop_limit = 1
  }

  credit_specification {
    cpu_credits = "standard"
  }

  root_block_device {
    volume_type = "gp3"
    volume_size = 12
    encrypted   = true
    tags        = local.tags
  }

  tags = local.tags

  # The boot script downloads packages, so the network has to work first.
  depends_on = [
    aws_route_table_association.public,
    aws_vpc_security_group_egress_rule.https,
  ]
}

resource "aws_ebs_volume" "data" {
  availability_zone = local.zone
  type              = "gp3"
  size              = 4
  encrypted         = true
  tags              = local.tags
}

resource "aws_volume_attachment" "data" {
  device_name                    = "/dev/sdf"
  volume_id                      = aws_ebs_volume.data.id
  instance_id                    = aws_instance.server.id
  stop_instance_before_detaching = true
}

resource "aws_scheduler_schedule" "nightly_stop" {
  count = var.stops_at_night ? 1 : 0

  name                         = "${local.name}-nightly-stop"
  schedule_expression          = "cron(0 23 * * ? *)"
  schedule_expression_timezone = "UTC"

  flexible_time_window {
    mode = "OFF"
  }

  target {
    arn      = "arn:aws:scheduler:::aws-sdk:ec2:stopInstances"
    role_arn = "arn:aws:iam::${var.account_id}:role/${aws_iam_role.this["scheduler"].name}"
    input    = jsonencode({ InstanceIds = [aws_instance.server.id] })
  }
}
