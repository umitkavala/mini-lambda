# mini-lambda: session plan

Seven sessions, two hours maximum each, one agent at a time.
You write no production code. You review plans, end-to-end tests, IAM and Terraform plans, and you approve every prod deployment.
Start a fresh agent session for each one.

## Before session 1

- Use a personal AWS account, with MFA on and a budget alert set. Nothing from work.
- Create a GitHub repo with `acc` and `prod` environments. Check that your GitHub plan supports required reviewers for your repo type. If not, start the prod deployment manually.

## 1. Guardrails and an empty service

> Read CLAUDE.md. Set up the Go skeleton, Makefile, linter with dependency rules and complexity limits, and CI. The service only has `/health` and `/version`, plus graceful shutdown. Then prove the guardrails work: on a throwaway branch, add a forbidden import, an overly complex function and a data race, and show me `make check` failing on each. Plan first.

Done when: CI blocks all three bad changes.

## 2. Pipeline to acc and prod

> Write the Terraform for acc and prod and the deployment pipeline described in CLAUDE.md. Do not apply anything. Explain every IAM permission and give me an itemised monthly cost estimate with sources. Plan first.

You review and apply the Terraform yourself. Then deploy one version that works and one that deliberately fails its smoke test.

Done when: both environments report the same commit, and the bad version rolled back without your help.

## 3. Contract tests and functions API

Your most important review.

> Write end-to-end tests for create, get, list and delete using the real AWS CLI and boto3. Include an unknown function and a duplicate create. Show me a table of scenario, expected result and AWS documentation page, then stop. After I approve, implement until they pass.

Done when: the tests pass in acc and the feature is live in prod.

## 4. Invoke, failures and timeouts

> Write end-to-end tests first, then stop for review: success, a handler that raises, one that sleeps past its timeout, one that kills its process, one that fails on import, a client that disconnects, and a function that tries to reach the instance metadata service. After approval, implement synchronous invoke with a new container for every call.

Done when: every failure returns a clear error, the metadata call is blocked, and no containers are left behind in acc.

If this does not fit in two hours, ship success and handler errors first.

## 5. Observability and warm pool

> First add structured logs with a request ID, metrics for calls, errors, latency, cold starts and running containers, and alerts for errors and low disk space. Ship that. Then give me two designs for warm reuse, idle reaping and a concurrency limit, with their race conditions. After I choose, build it behind a flag.

Done when: the flag has been on in acc under load before you turn it on in prod, and the metrics show the difference.

Then schedule a small function to run every few minutes in prod, and leave it for a few days. Session 6 needs real history.

## 6. Game day

Pick two and cause them in prod yourself. Do not tell the agent which:

- Fill the disk
- Restart Docker during calls
- Deploy a version that passes its smoke test but leaks containers
- Send more calls than the concurrency limit allows

> Something is wrong in prod. You have read-only logs and metrics. Give me your leading hypothesis, the evidence for and against it, and the safest way to restore service. Change nothing.

Done when: you have the time to detect, the time to restore, and a one-page postmortem.

## 7. Audit and teardown

Read all the code and Terraform yourself for the first hour. Then:

> Review this system as a sceptical outsider: leaks, races, unbounded growth, excess permissions and rollback gaps. Give evidence for each finding. Change nothing.

For each real finding, ask which guardrail should have caught it. Then run `terraform destroy` yourself and check the AWS console for leftovers.

## Bugs

> Bug: [what happened]. Write a test that reproduces it and show it failing. Then fix the cause, not the symptom.

## Log

| Session | My active minutes | Interventions and why | Caught by CI | Caught in acc | Reached prod | Time to restore |
|---|---|---|---|---|---|---|
| 1 | | | | | | |
| 2 | | | | | | |
| 3 | | | | | | |
| 4 | | | | | | |
| 5 | | | | | | |
| 6 | | | | | | |
| 7 | | | | | | |
