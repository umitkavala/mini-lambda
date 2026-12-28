#!/bin/bash
# Tests for check-metadata.sh and the firewall rule in boot.sh. "make metadata-test"
# runs this inside the container from server.Dockerfile.
#
# The contract under test: check-metadata.sh exits with 0 only when the server
# can reach the metadata service and a container cannot. A check that could not
# be carried out is a failure too.
#
#   PROBE_IMAGE  image with bash, used for the container's attempt
set -uo pipefail

readonly MODULE=/repo/infra/modules/environment
readonly METADATA=169.254.169.254
failed=0

# want NAME EXIT
want() {
  local got=0 output
  output=$(bash "$MODULE/check-metadata.sh" 2>&1) || got=$?
  if [[ $got == "$2" ]]; then
    echo "PASS $1"
  else
    echo "FAIL $1: exit $got, want $2. Output: $output"
    failed=$((failed + 1))
  fi
}

setup_failed() {
  echo "test setup failed: $*"
  exit 1
}

# Puts a fake metadata service outside the server, as in AWS.
start_metadata() {
  ip netns add metadata
  ip link add md0 type veth peer name md1 netns metadata
  ip addr add 169.254.169.1/24 dev md0
  ip link set md0 up
  ip -n metadata addr add $METADATA/24 dev md1
  ip -n metadata link set md1 up
  ip -n metadata route add default via 169.254.169.1
  MINILAMBDA_ADDR=$METADATA:80 ip netns exec metadata /repo/bin/fixture serve &
  local i
  for ((i = 0; i < 50; i++)); do
    timeout 1 bash -c "exec 3<>/dev/tcp/$METADATA/80" 2>/dev/null && return
    sleep 0.1
  done
  setup_failed "no fake metadata service"
}

add_rule() {
  local command
  command=$(sed -n "s/^ExecStart=\/bin\/sh -c '\(.*\)'$/\1/p" "$MODULE/boot.sh")
  [[ -n $command ]] || setup_failed "no firewall rule in boot.sh"
  sh -c "$command" 2>/dev/null
}

dockerd >/tmp/dockerd.log 2>&1 &
for ((i = 0; i < 100; i++)); do
  docker info >/dev/null 2>&1 && break
  sleep 0.2
done
((i < 100)) || setup_failed "Docker did not start"

want "fails when the server itself cannot reach metadata" 1
start_metadata
want "fails when a container can reach metadata" 1
add_rule
want "passes when only the server can reach metadata" 0
PROBE_IMAGE=127.0.0.1:1/missing want "fails when the container cannot run" 1

echo "$failed failed"
((failed == 0))
