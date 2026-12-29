#!/bin/bash
# Replaces the running service, and goes back if the new version is unhealthy.
# Usage: deploy.sh REPOSITORY DIGEST COMMIT
# Exit codes and settings are described in test/deploy/deploy_test.sh.
#
# The new version runs as "<name>-next" and takes over the name only after its
# smoke test. So "<name>" is always the last good version, even when a deploy
# is interrupted.
set -uo pipefail

readonly CURRENT=${MINILAMBDA_CONTAINER:-minilambda}
readonly NEXT=${CURRENT}-next
readonly ADDR=${MINILAMBDA_ADDR:-127.0.0.1:8080}
readonly DISK=${MINILAMBDA_DISK:-/var/lib/minilambda}
# A folder on the disk, not the disk itself: if the disk is missing, the folder
# is too, and the container cannot start and write to the system disk instead.
readonly DATA=$DISK/service
# The unprivileged user of our image.
readonly SERVICE_USER=65532:65532
readonly SMOKE_TIMEOUT=${SMOKE_TIMEOUT:-60}
# The service drains for 10 seconds, so it needs more than Docker's default 10.
readonly STOP_TIMEOUT=20

stop_with() {
  echo "$2" >&2
  exit "$1"
}

exists() { docker container inspect "$1" >/dev/null 2>&1; }

prepare_data_folder() {
  mountpoint -q "$DISK" || return 1
  mkdir -p "$DATA" && chown "$SERVICE_USER" "$DATA" && chmod 700 "$DATA"
}

create_next() {
  local -a logging=()
  if [[ -n ${LOG_GROUP:-} ]]; then
    # Non-blocking: slow logging must not slow down the service.
    logging=(--log-driver awslogs --log-opt "awslogs-group=$LOG_GROUP"
      --log-opt "awslogs-region=$AWS_REGION" --log-opt mode=non-blocking)
  fi
  docker create --name "$NEXT" --label project=mini-lambda \
    --network host --env "MINILAMBDA_ADDR=$ADDR" \
    --user "$SERVICE_USER" --env "MINILAMBDA_DATA_DIR=$DATA" \
    --mount "type=bind,source=$DATA,target=$DATA" \
    --read-only --cap-drop ALL --security-opt no-new-privileges \
    --memory 256m --pids-limit 256 \
    "${logging[@]}" "$1" >/dev/null
}

# healthy CONTAINER [COMMIT]
healthy() {
  local deadline=$((SECONDS + SMOKE_TIMEOUT))
  while ((SECONDS < deadline)); do
    [[ $(docker container inspect -f '{{.State.Running}}' "$1") == true ]] || return 1
    if curl -fsS -m 2 "http://$ADDR/health" >/dev/null 2>&1; then
      [[ -z ${2:-} || $(curl -fsS -m 2 "http://$ADDR/version") == *"\"commit\":\"$2\""* ]]
      return
    fi
    sleep 0.5
  done
  return 1
}

roll_back() {
  echo "smoke test failed, last output of the new version:" >&2
  docker logs --tail 20 "$NEXT" >&2
  docker rm -f "$NEXT" >/dev/null
  exists "$CURRENT" || stop_with 20 "there is no earlier version to go back to"
  if docker start "$CURRENT" >/dev/null && healthy "$CURRENT"; then
    stop_with 10 "rolled back to the earlier version"
  fi
  stop_with 20 "the earlier version did not come back"
}

main() {
  local repository=$1 digest=$2 commit=$3
  [[ $digest =~ ^sha256:[0-9a-f]{64}$ ]] || stop_with 2 "invalid digest"
  [[ $commit =~ ^[0-9a-f]{40}$ ]] || stop_with 2 "invalid commit"

  prepare_data_folder || stop_with 1 "the data disk is not ready"
  docker pull -q "$repository@$digest" >/dev/null || stop_with 1 "could not pull the image"

  if exists "$NEXT"; then
    if exists "$CURRENT"; then
      docker rm -f "$NEXT" >/dev/null
    else
      # Interrupted after its smoke test, just before it took over the name.
      docker rename "$NEXT" "$CURRENT"
    fi
  fi
  create_next "$repository@$digest" || stop_with 1 "could not create the container"

  if exists "$CURRENT"; then
    docker stop -t "$STOP_TIMEOUT" "$CURRENT" >/dev/null
  fi
  if ! docker start "$NEXT" >/dev/null || ! healthy "$NEXT" "$commit"; then
    roll_back
  fi

  docker update --restart unless-stopped "$NEXT" >/dev/null
  if exists "$CURRENT"; then docker rm "$CURRENT" >/dev/null; fi
  docker rename "$NEXT" "$CURRENT" || stop_with 20 "could not rename the new container"
  # Old images would slowly fill the disk. The label keeps this to our own.
  docker image prune --all --force --filter label=org.opencontainers.image.title=mini-lambda >/dev/null
  echo "deployed $commit"
}

(($# == 3)) || stop_with 2 "usage: deploy.sh REPOSITORY DIGEST COMMIT"
main "$@"
