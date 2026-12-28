#!/bin/bash
# Starts a deploy on a server through SSM and waits for its result.
# Usage: INSTANCE_ID=... DOCUMENT=... remote-deploy.sh DIGEST COMMIT
# Exit codes and settings are described in test/pipeline/remote_deploy_test.sh.
#
# CI logs are public. AWS errors can hold account details, so only the name of
# the error is printed. Read the full output in the SSM console.
set -uo pipefail

readonly ONLINE_TIMEOUT=${ONLINE_TIMEOUT:-300}
readonly DEPLOY_TIMEOUT=${DEPLOY_TIMEOUT:-600}
readonly POLL_INTERVAL=${POLL_INTERVAL:-5}

stop_with() {
  echo "$2"
  exit "$1"
}

send() {
  aws ssm send-command --instance-ids "$INSTANCE_ID" --document-name "$DOCUMENT" \
    --parameters "Digest=$1,Commit=$2" --query Command.CommandId --output text 2>&1
}

# Prints the command ID. A server that is still starting is not known to SSM yet.
send_when_online() {
  local deadline=$((SECONDS + ONLINE_TIMEOUT)) answer error
  while true; do
    answer=$(send "$@") && break
    error=$(grep -oE '\([A-Za-z]+\)' <<<"$answer" | head -n 1)
    if [[ $error != "(InvalidInstanceId)" ]]; then
      stop_with 1 "could not start the deploy ${error:-(unknown error)}"
    fi
    ((SECONDS < deadline)) || stop_with 1 "the server did not come online"
    sleep "$POLL_INTERVAL"
  done
  echo "$answer"
}

# Prints the final status and exit code.
wait_for_result() {
  local deadline=$((SECONDS + DEPLOY_TIMEOUT)) result
  while ((SECONDS < deadline)); do
    # This fails at first, because AWS needs a moment to register the command.
    result=$(aws ssm get-command-invocation --instance-id "$INSTANCE_ID" --command-id "$1" \
      --query '[Status,ResponseCode]' --output text 2>/dev/null)
    case $result in
      "" | Pending* | InProgress* | Delayed* | Cancelling*) sleep "$POLL_INTERVAL" ;;
      *)
        echo "$result"
        return
        ;;
    esac
  done
  echo "Unfinished -1"
}

(($# == 2)) || stop_with 1 "usage: remote-deploy.sh DIGEST COMMIT"
command_id=$(send_when_online "$@") || stop_with 1 "$command_id"
echo "deploy started"
read -r status code <<<"$(wait_for_result "$command_id")"

case "$status $code" in
  "Success 0") stop_with 0 "deployed $2" ;;
  "Failed 10") stop_with 10 "the new version failed its smoke test and was rolled back" ;;
  "Failed 20") stop_with 20 "the new version failed and the service is DOWN" ;;
  *) stop_with 1 "the deploy failed: $status, exit code $code" ;;
esac
