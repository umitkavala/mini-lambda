#!/bin/bash
# Tests for scripts/remote-deploy.sh, with a fake "aws". Run "make pipeline-test".
#
# The contract under test:
#
#   INSTANCE_ID=... DOCUMENT=... remote-deploy.sh DIGEST COMMIT
#
#   exit 0, 10, 20  the exit code of deploy.sh on the server
#   exit 1          anything else went wrong
#
#   ONLINE_TIMEOUT  seconds to wait for a server that is starting (default 300)
#   DEPLOY_TIMEOUT  seconds to wait for the deploy to finish      (default 600)
#   POLL_INTERVAL   seconds between two requests                  (default 5)
#
# CI logs are public, so the script never prints what AWS returns.
set -uo pipefail
cd "$(dirname "$0")/../.." || exit 1

export SECRET_ID=i-0feedfacefeedface
DIGEST=sha256:$(printf 'a%.0s' {1..64})
COMMIT=$(printf 'b%.0s' {1..40})
readonly DIGEST COMMIT
name=setup
failed=0

calls() { grep -c "^ssm $1" "$STATE/calls" 2>/dev/null; }

fake_aws() {
  echo "$*" >>"$STATE/calls"
  case "$1 $2" in
    "ssm send-command")
      if (($(calls send-command) <= FAILING_SENDS)); then
        echo "An error occurred ($SEND_ERROR) when calling SendCommand for $SECRET_ID" >&2
        return 254
      fi
      echo 11111111-2222-3333-4444-555555555555
      ;;
    "ssm get-command-invocation")
      # Right after sending, AWS may not know the command yet.
      case $(calls get-command-invocation) in
        1)
          echo "An error occurred (InvocationDoesNotExist) for $SECRET_ID" >&2
          return 254
          ;;
        2) printf 'InProgress\t-1\n' ;;
        *) printf '%b\n' "$RESULT" ;;
      esac
      ;;
    *)
      echo "unexpected call: $*" >&2
      return 1
      ;;
  esac
}

fail() {
  echo "FAIL $name: $*"
  failed=$((failed + 1))
}

# run NAME WANT_EXIT FAILING_SENDS SEND_ERROR RESULT
run() {
  name=$1
  local want=$2 got=0 output
  STATE=$(mktemp -d)
  export STATE FAILING_SENDS=$3 SEND_ERROR=$4 RESULT=$5
  output=$(PATH="$FAKE_BIN:$PATH" INSTANCE_ID=$SECRET_ID DOCUMENT=mini-lambda-acc-deploy \
    ONLINE_TIMEOUT=2 DEPLOY_TIMEOUT=2 POLL_INTERVAL=0.1 \
    timeout 20 bash scripts/remote-deploy.sh "$DIGEST" "$COMMIT" 2>&1) || got=$?
  if [[ $got != "$want" ]]; then
    fail "exit $got, want $want. Output: $output"
  elif [[ $output == *"$SECRET_ID"* ]]; then
    fail "the output contains the instance ID"
  else
    echo "PASS $name"
  fi
}

export -f fake_aws calls
FAKE_BIN=$(mktemp -d)
printf '#!/bin/bash\nfake_aws "$@"\n' >"$FAKE_BIN/aws"
chmod +x "$FAKE_BIN/aws"

run "successful deploy" 0 0 - 'Success\t0'
sent=$(grep '^ssm send-command' "$STATE/calls" 2>/dev/null)
for part in "$SECRET_ID" mini-lambda-acc-deploy "$DIGEST" "$COMMIT"; do
  [[ $sent == *"$part"* ]] || fail "the command was sent without $part"
done

run "rolled back" 10 0 - 'Failed\t10'
run "nothing left running" 20 0 - 'Failed\t20'
run "other failure on the server" 1 0 - 'Failed\t2'
run "command timed out on the server" 1 0 - 'TimedOut\t-1'
run "waits for a server that is starting" 0 3 InvalidInstanceId 'Success\t0'
run "server never comes online" 1 9999 InvalidInstanceId 'Success\t0'
run "deploy never finishes" 1 0 - 'InProgress\t-1'

run "access denied is not retried" 1 9999 AccessDeniedException 'Success\t0'
[[ $(calls send-command) == 1 ]] || fail "want exactly 1 attempt"

echo "$failed failed"
((failed == 0))
