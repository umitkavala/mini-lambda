#!/bin/bash
# Tests for deploy.sh. Run them with "make deploy-test", which starts this file
# inside the container from server.Dockerfile.
#
# The contract under test:
#
#   deploy.sh REPOSITORY DIGEST COMMIT
#
#   exit 0   the new version is running and passed its smoke test
#   exit 1   failed before the running version was touched
#   exit 2   invalid input, nothing was done
#   exit 10  the new version failed its smoke test and the old one is back
#   exit 20  the new version failed and there was nothing to go back to
#
#   MINILAMBDA_ADDR       address of the service      (default 127.0.0.1:8080)
#   MINILAMBDA_CONTAINER  container name              (default minilambda)
#   MINILAMBDA_DISK       mount point of the data disk (default /var/lib/minilambda)
#   SMOKE_TIMEOUT         seconds to become healthy   (default 60)
#
#   The service may write only to MINILAMBDA_DATA_DIR, a folder on the data disk.
#   It has the same path inside and outside the container.
set -uo pipefail

readonly DEPLOY=/repo/infra/modules/environment/deploy.sh
readonly REGISTRY=127.0.0.1:5000
readonly REPO=$REGISTRY/minilambda
readonly DISK=/var/lib/minilambda

fail() {
  echo "    $*"
  exit 1
}

digest() { curl -fsS "http://$REGISTRY/digest/$1"; }

# Each fixture image reports a commit of one repeated character.
commit_of() {
  local char
  case $1 in
    v1) char=1 ;; v2) char=2 ;; unhealthy) char=a ;;
    crash) char=b ;; hang) char=c ;; slowstop) char=d ;;
    *) char=f ;;
  esac
  printf "$char%.0s" {1..40}
}

# deploy WANT_EXIT IMAGE [COMMIT]
deploy() {
  local got=0
  bash "$DEPLOY" "$REPO" "$(digest "$2")" "${3-$(commit_of "$2")}" >"$LOG" 2>&1 || got=$?
  [[ $got == "$1" ]] || fail "deploy $2: exit $got, want $1. Output: $(tail -n 5 "$LOG")"
}

version() { curl -fsS -m 2 "http://$MINILAMBDA_ADDR/version" 2>/dev/null; }

serving() {
  local got
  got=$(version) || fail "nothing is serving, want $1"
  [[ $got == *"\"$(commit_of "$1")\""* ]] || fail "serving $got, want $1"
}

container_id() { docker inspect -f '{{.Id}} {{.State.StartedAt}}' "$MINILAMBDA_CONTAINER"; }

# Counts every container of this test, whatever suffix the script gives it.
want_running() {
  local got
  got=$(docker ps -q --filter "name=^$MINILAMBDA_CONTAINER" | wc -l)
  [[ $got == "$1" ]] || fail "$got containers running, want $1"
}

test_first_deploy() {
  deploy 0 v1
  serving v1
}

test_upgrade_replaces_the_running_version() {
  deploy 0 v1
  deploy 0 v2
  serving v2
  want_running 1
}

test_unhealthy_version_is_rolled_back() {
  deploy 0 v1
  deploy 10 unhealthy
  serving v1
  want_running 1
}

test_crashing_version_is_rolled_back() {
  deploy 0 v1
  deploy 10 crash
  serving v1
  want_running 1
}

test_hanging_version_is_rolled_back() {
  deploy 0 v1
  deploy 10 hang
  serving v1
  want_running 1
}

# This is also how the rollback drill works.
test_wrong_commit_is_rolled_back() {
  deploy 0 v1
  deploy 10 v2 "$(commit_of other)"
  serving v1
}

test_deploy_works_after_a_rollback() {
  deploy 0 v1
  deploy 10 unhealthy
  deploy 0 v2
  serving v2
}

test_failed_first_deploy_leaves_nothing_running() {
  deploy 20 unhealthy
  ! version >/dev/null || fail "still serving, want nothing"
  want_running 0
}

test_failed_pull_leaves_the_running_version_alone() {
  deploy 0 v1
  local before got=0
  before=$(container_id)
  bash "$DEPLOY" "$REPO" "sha256:$(printf '0%.0s' {1..64})" "$(commit_of v2)" >"$LOG" 2>&1 || got=$?
  [[ $got == 1 ]] || fail "exit $got, want 1"
  [[ $(container_id) == "$before" ]] || fail "the running container was restarted or replaced"
  serving v1
}

test_invalid_input_is_rejected() {
  deploy 0 v1
  local before good commit input got
  before=$(container_id)
  good=$(digest v2)
  commit=$(commit_of v2)
  local -a inputs=(
    "|$commit"
    "latest|$commit"
    "sha256:123|$commit"
    "${good}0|$commit"
    "$good;touch /tmp/injected|$commit"
    "$good|"
    "$good|main"
    "$good|\$(touch /tmp/injected)"
  )
  for input in "${inputs[@]}"; do
    got=0
    bash "$DEPLOY" "$REPO" "${input%%|*}" "${input#*|}" >"$LOG" 2>&1 || got=$?
    [[ $got == 2 ]] || fail "input '$input': exit $got, want 2"
  done
  [[ ! -e /tmp/injected ]] || fail "input was run as a command"
  [[ $(container_id) == "$before" ]] || fail "the running container was restarted or replaced"
}

# The server can stop at any moment, for example in the nightly acc shutdown.
test_interrupted_deploy_keeps_the_good_version() {
  deploy 0 v1
  # setsid gives the script its own process group, so all of it can be killed.
  SMOKE_TIMEOUT=60 setsid bash "$DEPLOY" "$REPO" "$(digest hang)" "$(commit_of hang)" >"$LOG" 2>&1 &
  local pid=$! i
  for ((i = 0; i < 100; i++)); do
    [[ $(version) == *"$(commit_of hang)"* ]] && break
    sleep 0.1
  done
  ((i < 100)) || fail "the new version never started. Output: $(tail -n 5 "$LOG")"
  kill -KILL -- "-$pid"
  wait "$pid" 2>/dev/null

  deploy 10 unhealthy
  serving v1
  want_running 1
}

# The service drains for up to 10 seconds, also Docker's default kill limit.
test_old_version_gets_time_to_drain() {
  deploy 0 slowstop
  local id code events
  id=$(docker inspect -f '{{.Id}}' "$MINILAMBDA_CONTAINER")
  docker events --filter "container=$id" --filter event=die \
    --format '{{.Actor.Attributes.exitCode}}' >"$LOG.events" &
  events=$!
  sleep 0.5
  deploy 0 v2
  kill "$events"
  code=$(head -n 1 "$LOG.events")
  [[ $code == 0 ]] || fail "old version exited with '$code', want 0 (137 means killed while draining)"
}

# want_setting NAME FORMAT VALUE
want_setting() {
  local got
  got=$(docker inspect -f "$2" "$MINILAMBDA_CONTAINER")
  [[ $got == "$3" ]] || fail "$1 = '$got', want '$3'"
}

test_container_is_locked_down() {
  deploy 0 v1
  want_setting "network mode" '{{.HostConfig.NetworkMode}}' host
  want_setting "project label" '{{index .Config.Labels "project"}}' mini-lambda
  want_setting "restart policy" '{{.HostConfig.RestartPolicy.Name}}' unless-stopped
  want_setting "read-only root" '{{.HostConfig.ReadonlyRootfs}}' true
  want_setting "privileged" '{{.HostConfig.Privileged}}' false
  want_setting "dropped capabilities" '{{.HostConfig.CapDrop}}' '[ALL]'
  want_setting "security options" '{{.HostConfig.SecurityOpt}}' '[no-new-privileges]'
  want_setting "has a memory limit" '{{gt .HostConfig.Memory 0}}' true
  want_setting "process limit" '{{.HostConfig.PidsLimit}}' 256
  want_setting "user" '{{.Config.User}}' 65532:65532
  # Session 4 needs the Docker socket. Until then, only the data folder is mounted.
  want_setting "mounts" '{{range .Mounts}}{{.Type}} {{.Source}} {{.Destination}} {{.RW}};{{end}}' \
    "bind $DISK/service $DISK/service true;"
}

# Each fixture adds its commit to a file in the data folder when it starts.
test_data_survives_an_upgrade() {
  local file="$DISK/service/started-${MINILAMBDA_ADDR#*:}" got
  deploy 0 v1
  deploy 0 v2
  got=$(cat "$file" 2>&1)
  [[ $got == "$(commit_of v1)"$'\n'"$(commit_of v2)" ]] || fail "data folder holds '$got', want v1 and v2"
}

test_data_folder_is_private() {
  deploy 0 v1
  local got
  got=$(stat -c '%u:%g %a' "$DISK/service" 2>&1)
  [[ $got == "65532:65532 700" ]] || fail "data folder is '$got', want '65532:65532 700'"
}

# Otherwise functions would silently land on the system disk, and get lost when
# the server is replaced.
test_missing_data_disk_stops_the_deploy() {
  deploy 0 v1
  local before
  before=$(container_id)
  mkdir -p /tmp/not-a-disk
  MINILAMBDA_DISK=/tmp/not-a-disk deploy 1 v2
  [[ $(container_id) == "$before" ]] || fail "the running container was restarted or replaced"
  serving v1
}

start_server() {
  # Stands in for the data disk.
  mkdir -p "$DISK" && mount -t tmpfs tmpfs "$DISK" || return 1
  dockerd >/tmp/dockerd.log 2>&1 &
  /repo/bin/fixture registry >/tmp/registry.log 2>&1 &
  local i
  for ((i = 0; i < 150; i++)); do
    docker info >/dev/null 2>&1 && digest v1 >/dev/null 2>&1 && break
    sleep 0.2
  done
  # Prove the fixtures work, so a failing test can only be about deploy.sh.
  docker pull -q "$REPO@$(digest v1)" >/dev/null && return
  tail -n 15 /tmp/dockerd.log /tmp/registry.log
  return 1
}

# Every test gets its own port and container name, so they run in parallel.
main() {
  start_server || fail "test setup failed"
  local -a tests pids
  local i failed=0
  mapfile -t tests < <(compgen -A function test_)
  for i in "${!tests[@]}"; do
    MINILAMBDA_ADDR=127.0.0.1:$((18001 + i)) MINILAMBDA_CONTAINER=${tests[i]}- SMOKE_TIMEOUT=5 \
      LOG=/tmp/${tests[i]}.log bash "$0" "${tests[i]}" >"/tmp/${tests[i]}.out" 2>&1 &
    pids[i]=$!
  done
  for i in "${!tests[@]}"; do
    if wait "${pids[i]}"; then
      echo "PASS ${tests[i]}"
    else
      echo "FAIL ${tests[i]}"
      cat "/tmp/${tests[i]}.out"
      failed=$((failed + 1))
    fi
  done
  echo "${#tests[@]} tests, $failed failed"
  ((failed == 0))
}

if (($# == 1)); then "$1"; else main; fi
