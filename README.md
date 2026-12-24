# mini-lambda

## Deployments

| Environment | How it deploys |
|---|---|
| acc | Automatically on every push to `main` |
| prod | Manually: `gh workflow run deploy.yml --ref main -f environment=prod` |

The deploy step is a placeholder for now.

## AWS costs

Tag every resource with `project=lambda-learning`, so that the
`lambda-learning` budget counts it.
