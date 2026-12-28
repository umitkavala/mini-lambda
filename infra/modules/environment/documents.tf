# The only thing the pipeline can run on a server. The allowed patterns keep the
# parameters from carrying commands of their own.
resource "aws_ssm_document" "deploy" {
  name          = "${local.name}-deploy"
  document_type = "Command"
  tags          = local.tags

  content = jsonencode({
    schemaVersion = "2.2"
    description   = "Deploy a mini-lambda image, and roll back if it is unhealthy"
    parameters = {
      Digest = { type = "String", allowedPattern = "^sha256:[0-9a-f]{64}$" }
      Commit = { type = "String", allowedPattern = "^[0-9a-f]{40}$" }
    }
    mainSteps = [{
      action = "aws:runShellScript"
      name   = "deploy"
      inputs = {
        timeoutSeconds = "600"
        runCommand = [
          "set -eu",
          "umask 077",
          "export AWS_REGION=${local.region} LOG_GROUP=${local.log_group}",
          # /run is in memory, so the registry login never reaches the disk.
          "export DOCKER_CONFIG=/run/mini-lambda",
          "mkdir -p /run/mini-lambda",
          # Encoded, because SSM would read Docker's {{ }} as its own parameters.
          "echo ${filebase64("${path.module}/check-metadata.sh")} | base64 -d >/run/mini-lambda/check-metadata.sh",
          "bash /run/mini-lambda/check-metadata.sh",
          "echo ${filebase64("${path.module}/deploy.sh")} | base64 -d >/run/mini-lambda/deploy.sh",
          "aws ecr get-login-password | docker login --username AWS --password-stdin ${local.registry} >/dev/null 2>&1",
          "bash /run/mini-lambda/deploy.sh ${local.repository} '{{ Digest }}' '{{ Commit }}'",
        ]
      }
    }]
  })
}

# Lets the end-to-end tests reach the service, and no other port or host.
resource "aws_ssm_document" "tunnel" {
  count = var.allows_tunnel ? 1 : 0

  name          = "${local.name}-tunnel"
  document_type = "Session"
  tags          = local.tags

  content = jsonencode({
    schemaVersion = "1.0"
    description   = "Forward a local port to the mini-lambda control API"
    sessionType   = "Port"
    parameters = {
      localPortNumber = { type = "String", default = "0", allowedPattern = "^[0-9]{1,5}$" }
    }
    properties = {
      type            = "LocalPortForwarding"
      portNumber      = "8080"
      localPortNumber = "{{ localPortNumber }}"
    }
  })
}
