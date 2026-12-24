# mini-lambda

A small clone of AWS Lambda. Go, with Docker containers as execution environments.
It runs in two deployed environments, acc and prod, and changes reach them only through the pipeline.
The real AWS CLI and boto3, pointed at our endpoint, are the judges of correct behaviour.

## Scope

In:
- CreateFunction (zip upload), GetFunction, ListFunctions, DeleteFunction
- Synchronous Invoke (RequestResponse)
- One runtime: Python, using the public AWS Lambda Python base image
- Lambda Runtime API: next invocation, response, error, init error
- Timeouts, warm environment reuse, idle reaping, a concurrency limit

Out. Do not build these, even if they look easy:
- Real IAM or signature checks, VPC, layers, versions, aliases, extensions
- Event sources, SQS, function URLs, streaming responses
- Firecracker, multi-host scheduling, a UI
- Async invoke (stretch goal, only when asked)

## Architecture

| Package | Owns | May import |
|---|---|---|
| `cmd/minilambda` | Wiring and config | everything |
| `internal/api` | AWS-compatible HTTP, error mapping | `domain` |
| `internal/scheduler` | Environment choice, warm pool, concurrency, timeouts | `domain` |
| `internal/runtimeapi` | HTTP API that containers poll | `domain` |
| `internal/sandbox` | Docker lifecycle. The only package that touches Docker | `domain` |
| `internal/store` | Function metadata and code on disk | `domain` |
| `internal/domain` | Types and interfaces | standard library only |

These rules are enforced by the linter. If a rule blocks you, stop and ask. Do not relax it.

## Expected behaviour

- Unknown function: 404 `ResourceNotFoundException`
- Duplicate create: 409 `ResourceConflictException`
- Concurrency limit reached: 429 `TooManyRequestsException`
- Handler exception: HTTP 200 with the `X-Amz-Function-Error: Unhandled` header
- Timeout: reported as a function error like above, and that environment is destroyed, never reused
- One environment handles one invocation at a time
- Default function timeout: 3 seconds

If you are unsure how AWS behaves, check the AWS documentation. If it is still unclear, ask. Do not guess.

## Working rules

1. Plan first. List the files, tests and open questions, then wait for approval.
2. Write end-to-end tests before application code, then stop for review.
3. For a bug, first write a test that fails because of it, and show the failure.
4. Never delete, skip or weaken a test to make it pass. If a test looks wrong, stop and explain.
5. `test/e2e` is locked after review. Ask before changing it.
6. Keep each change small enough to describe in one sentence.
7. Do not add a dependency without asking.
8. Finish only when `make check` passes, and show its output.

## Checks

- `make check`: format, vet, lint, dependency rules, complexity limits, unit tests with `-race`
- `make e2e`: starts the server and runs the AWS CLI and boto3 suites against it
- `make perf`: measures cold and warm invoke latency and fails on a regression against the saved baseline

## Deployment

- Personal AWS account, one small EC2 instance per environment, all in Terraform under `infra/`. acc and prod use the same modules.
- Build the image once. Promote the same digest from acc to prod. Never rebuild for prod.
- Order: `make check`, build, deploy to acc, e2e against acc, human approval, deploy to prod, smoke test, automatic rollback if the smoke test fails.
- GitHub Actions gets AWS access through OIDC, with a separate role per environment. No long-lived AWS keys.
- Deploy through SSM. No SSH.
- On shutdown, stop accepting calls and drain running ones.
- Stored data must stay readable by the previous version, or rollback is broken.
- `/version` returns the git commit and build time.
- Risky behaviour ships behind a flag that is off by default in prod.

### What the agent may do

- acc: change it through a pull request and the pipeline, and read its logs and metrics.
- prod: read logs and metrics only, with a read-only role.
- Never run `terraform apply`, approve a deployment, change IAM or edit a server directly. Propose the change and let a human do it.

## Safety

- This runs arbitrary code and Docker is not a strong security boundary. Only run functions written for this project.
- The control API binds to 127.0.0.1 in every environment, so on a server it is reached only through an SSM tunnel. Never open an inbound port.
- Function containers must not reach the instance metadata service. Require IMDSv2 with a hop limit of 1, block the address as well, and test this in acc. The runtime API must be reachable from our containers but not from the local network.
- Containers get memory, CPU and process limits, and never get the Docker socket or host credentials.
- Tests use dummy AWS credentials and always pass an explicit endpoint URL, so tests cannot call the real Lambda service.
- Label every container we create. Clean up by that label only.
