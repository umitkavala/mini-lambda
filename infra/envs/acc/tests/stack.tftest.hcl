# Creates the stack against a mocked AWS. test/infra checks the result.
mock_provider "aws" {
  mock_resource "aws_instance" {
    defaults = {
      arn = "arn:aws:ec2:eu-north-1:123456789012:instance/i-0123456789abcdef0"
    }
  }
}

variables {
  account_id = "123456789012"
}

run "stack" {
  command = apply
}
