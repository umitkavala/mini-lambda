# mini-lambda

## Development

Needs Go, make, gcc and curl on Linux amd64. `make check` downloads a pinned linter into `bin/`.
`make e2e` also needs the AWS CLI and Python 3 with `venv`. It installs a pinned boto3 into `bin/`.

| Command | What it does |
|---|---|
| `make check` | Format, vet, lint, import and complexity rules, unit tests with `-race` |
| `make e2e` | Builds the binary and tests it from the outside |

`bin/minilambda` listens on `127.0.0.1:8080`. Set `MINILAMBDA_ADDR` to change
it; only loopback IP addresses are accepted.

## Deployments

| Environment | How it deploys |
|---|---|
| acc | Automatically on every push to `main` |
| prod | Manually: `gh workflow run deploy.yml --ref main -f environment=prod` |

The deploy step is a placeholder for now.

## AWS costs

Tag every resource with `project=lambda-learning`, so that the
`lambda-learning` budget counts it.
