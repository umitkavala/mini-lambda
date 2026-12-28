# Infrastructure

| Stack | Contains |
|---|---|
| `shared` | Terraform state bucket, image registry, GitHub's OIDC login, build role, agent role |
| `envs/acc`, `envs/prod` | One server each, with its own network, roles, logs and data disk |

Both environments use `modules/environment`. Only acc stops at 23:00 UTC every
night, and only acc has a tunnel for the end-to-end tests.

The AWS account is shared with another project. Every resource here is new and is
named `mini-lambda*`. The tag `project=lambda-learning` feeds the budget, and
`app=mini-lambda` separates these costs from other work with the same project
tag. `make infra-check` enforces this without AWS credentials.

## Apply

Only a person applies, from their own machine. CI never plans or applies, because
its logs are public. Read each plan first: it must show nothing to change or
destroy that you do not recognise.

Run `make tools` once, then from the repository root:

```bash
export AWS_PROFILE=<your profile>
tf() { "$(git rev-parse --show-toplevel)/bin/terraform-1.17.3" "$@"; }
```

These files hold account details and are ignored by git:

```hcl
# infra/backend.hcl
bucket = "mini-lambda-state-<random suffix>"

# infra/shared/terraform.tfvars
account_id          = "<account ID>"
state_bucket_name   = "mini-lambda-state-<same suffix>"
agent_principal_arn = "<ARN of the IAM user the agent runs as>"

# infra/envs/acc/terraform.tfvars and infra/envs/prod/terraform.tfvars
account_id = "<account ID>"

# infra/shared/backend_override.tf, only until the state bucket exists
terraform {
  backend "local" {}
}
```

1. Create `shared` with its state on your machine:

   ```bash
   cd infra/shared
   tf init && tf plan -out=shared.tfplan && tf apply shared.tfplan
   ```

2. Delete `backend_override.tf` and move the state into the new bucket:

   ```bash
   tf init -migrate-state -backend-config=../backend.hcl
   ```

3. Create acc, then the same for prod:

   ```bash
   cd ../envs/acc
   tf init -backend-config=../../backend.hcl
   tf plan -out=acc.tfplan && tf apply acc.tfplan
   ```

Changing `boot.sh` or the AMI replaces the server. The data disk is kept, but the
instance ID changes and the service is gone until the next deploy.

## Connect GitHub

Do this once, after applying. Run it from the repository root.

1. Let only `main` use the environments, which hold the AWS roles. The second
   command repeats prod's reviewer, because it replaces all protection rules.

   ```bash
   repo=repos/umitkavala/mini-lambda
   branches='"deployment_branch_policy":{"protected_branches":true,"custom_branch_policies":false}'
   gh api -X PUT $repo/environments/acc --input - <<<"{$branches}"
   gh api -X PUT $repo/environments/prod --input - \
     <<<"{$branches,\"reviewers\":[{\"type\":\"User\",\"id\":$(gh api user --jq .id)}]}"
   ```

2. Store the role ARNs and instance IDs as secrets, which GitHub hides in logs:

   ```bash
   out() { tf -chdir="infra/$1" output -raw "$2"; }
   out shared build_role_arn | gh secret set BUILD_ROLE_ARN
   for env in acc prod; do
     out envs/$env deploy_role_arn | gh secret set DEPLOY_ROLE_ARN --env $env
     out envs/$env instance_id | gh secret set INSTANCE_ID --env $env
   done
   ```

   Set `INSTANCE_ID` again whenever Terraform replaces a server.

## Deploy

Merging to `main` runs the checks, builds one image, deploys it to acc and tests
it there. Prod then waits for approval and gets the same image.

Before every deploy the server checks that containers cannot reach the metadata
service. After it, the server checks `/health` and `/version` and goes back to
the earlier version if either is wrong. The service is down for a few seconds
while the versions change places.

To practise a rollback:

```bash
gh workflow run deploy.yml -f drill=acc   # or prod, which asks for approval
```

The run is green only when the server rolled back. It needs an earlier deploy to
go back to.

To see why a deploy failed, open Run Command in the Systems Manager console. The
pipeline does not print it, because its logs are public.

## IAM permissions

`test/infra/iam_test.go` holds the exact list. `*` appears only where AWS has no
narrower scope for the action, or for a read that is explained below.

### Build: `mini-lambda-build`

Used by GitHub Actions, only on `main`.

| Permission | Resource | Why |
|---|---|---|
| `ecr:GetAuthorizationToken` | `*` | Log in to the registry |
| `ecr:BatchCheckLayerAvailability`, `InitiateLayerUpload`, `UploadLayerPart`, `CompleteLayerUpload`, `PutImage` | Our repository | Push an image |
| `ecr:BatchGetImage` | Our repository | Find an image that was already built, instead of building it again |

### Deploy: `mini-lambda-<env>-deploy`

Used by GitHub Actions, only in the GitHub environment with the same name.

| Permission | Resource | Why |
|---|---|---|
| `ssm:SendCommand` | Our deploy document and our server | Start a deploy. No other command can be run |
| `ssm:GetCommandInvocation` | `*` | Read the result. With the command and instance ID it could also read another project's result |
| `ssm:StartSession` (acc) | Our tunnel document and our server | Run the end-to-end tests. A condition blocks AWS's default shell |
| `ssm:TerminateSession`, `ssmmessages:OpenDataChannel` (acc) | Sessions this role started | Use and close the tunnel |
| `ec2:StartInstances` (acc) | Our server | Start acc after its nightly stop |

### Server: `mini-lambda-<env>-instance`

| Permission | Resource | Why |
|---|---|---|
| `ssm:UpdateInstanceInformation` | `*` | Register with Systems Manager |
| `ssmmessages:*Channel` (4 actions) | `*` | Receive commands and tunnels |
| `ec2messages:*` (6 actions) | `*` | Receive commands and report their results |
| `ecr:GetAuthorizationToken` | `*` | Log in to the registry |
| `ecr:BatchGetImage`, `GetDownloadUrlForLayer` | Our repository | Pull the image |
| `logs:CreateLogStream`, `PutLogEvents` | Its own log group | Write the service's logs |

This replaces AWS's `AmazonSSMManagedInstanceCore`, which can also read every SSM
parameter in the account.

### Nightly stop: `mini-lambda-acc-scheduler`

`ec2:StopInstances` on the acc server. Used by EventBridge Scheduler.

### Agent: `mini-lambda-agent-read`

| Permission | Resource | Why |
|---|---|---|
| `logs:DescribeLogStreams`, `FilterLogEvents`, `GetLogEvents`, `StartQuery` | `/mini-lambda/*` log groups | Read and search our logs |
| `logs:GetQueryResults` | `*` | Fetch the result of a search |
| `cloudwatch:GetMetricData`, `GetMetricStatistics`, `ListMetrics` | `*` | Read metrics. This includes the other project's metrics |

This role limits an agent only if it has no other credentials on the machine.

## Monthly cost

USD, without VAT, for 730 hours. acc is assumed to run 60 hours. Rates come from
the AWS Price List API for eu-north-1, effective 2026-12-01.

| Item | Rate | Cost |
|---|---|---|
| prod `t4g.micro` | $0.0086 per hour | $6.28 |
| acc `t4g.micro` | $0.0086 per hour | $0.52 |
| Public IPv4 addresses | $0.005 per hour each | $3.95 |
| Disks, 2 × 16 GB gp3 | $0.0836 per GB | $2.68 |
| Logs, about 0.2 GB | $0.54 per GB in, $0.028 per GB stored | $0.11 |
| Images, about 0.4 GB | $0.10 per GB | $0.04 |
| Terraform state | $0.023 per GB | under $0.01 |
| SSM commands and tunnels | [free on EC2](https://aws.amazon.com/systems-manager/pricing/) | $0 |
| **Total** | | **about $13.60** |

If acc ran all month, the total would be about $22.70.

## Teardown

1. `tf destroy` in `envs/prod`, then in `envs/acc`. This deletes the data disks.
2. Check that no other project uses the GitHub OIDC provider. If one does, first
   run `tf state rm aws_iam_openid_connect_provider.github` in `shared`.
3. In `shared`, put `backend_override.tf` back, run `tf init -migrate-state`,
   empty the state bucket including its old versions, and run `tf destroy`.
