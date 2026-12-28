#!/bin/bash
# Tests for the service image. Run them with "make image-test".
# Usage: image_test.sh CURL_IMAGE, any image that contains curl.
set -euo pipefail

readonly LABEL=project=mini-lambda-test
readonly COMMIT=1234567890123456789012345678901234567890
readonly BUILT=2026-01-02T03:04:05Z
readonly NAME=minilambda-image-test-$$
trap 'docker rm -f "$NAME" >/dev/null 2>&1 || true' EXIT

fail() {
  echo "FAIL image: $*"
  exit 1
}

build() {
  docker build -q --platform "$1" --label "$LABEL" \
    --build-arg COMMIT=$COMMIT --build-arg BUILD_TIME=$BUILT .
}

# The servers are ARM; the machine running this test may not be.
arm=$(build linux/arm64) || fail "arm64 build failed"
[[ $(docker inspect -f '{{.Architecture}}' "$arm") == arm64 ]] || fail "arm64 build is not arm64"

image=$(build "linux/$(docker version -f '{{.Server.Arch}}')") || fail "native build failed"
user=$(docker inspect -f '{{.Config.User}}' "$image")
[[ -n $user && $user != 0* && $user != root* ]] || fail "runs as root (user '$user')"

docker run -d --name "$NAME" --label "$LABEL" --read-only --cap-drop ALL "$image" >/dev/null
version=$(docker run --rm --label "$LABEL" --network "container:$NAME" "$1" \
  curl -fsS --retry 10 --retry-delay 1 --retry-connrefused http://127.0.0.1:8080/version) ||
  fail "/version did not answer"
[[ $version == *"\"$COMMIT\""* && $version == *"\"$BUILT\""* ]] || fail "/version = $version"

docker stop "$NAME" >/dev/null
code=$(docker inspect -f '{{.State.ExitCode}}' "$NAME")
[[ $code == 0 ]] || fail "exit code after stop = $code, want 0"
echo "PASS image"
