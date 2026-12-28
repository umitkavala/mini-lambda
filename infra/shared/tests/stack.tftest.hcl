# Creates the stack against a mocked AWS. test/infra checks the result.
mock_provider "aws" {}

variables {
  account_id          = "123456789012"
  state_bucket_name   = "mini-lambda-state-example"
  agent_principal_arn = "arn:aws:iam::123456789012:user/example"
}

run "stack" {
  command = apply
}
