#!/bin/bash
# Succeeds only when this server can reach the instance metadata service and a
# container cannot. A container that can would hold the server's AWS credentials.
set -uo pipefail

readonly PROBE_IMAGE=${PROBE_IMAGE:-public.ecr.aws/amazonlinux/amazonlinux:2023-minimal@sha256:115cd96018a95d1e173735e9f947986b0fe2bd6015e4e3f6e9dea9130f303c65}
readonly PROBE='if timeout 3 bash -c "exec 3<>/dev/tcp/169.254.169.254/80" 2>/dev/null
  then echo reachable; else echo blocked; fi'

# Without this, a container that is cut off for another reason would pass.
if [[ $(bash -c "$PROBE") != reachable ]]; then
  echo "metadata check failed: the server itself cannot reach the metadata service" >&2
  exit 1
fi

result=$(docker run --rm --label project=mini-lambda --memory 64m --pids-limit 32 \
  "$PROBE_IMAGE" bash -c "$PROBE")
if [[ $result != blocked ]]; then
  echo "metadata check failed: want a container to be blocked, got '${result:-no answer}'" >&2
  exit 1
fi
echo "containers cannot reach the metadata service"
