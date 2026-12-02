#!/usr/bin/env bash
# End-to-end test of the n8n role on throwaway Docker-in-Docker hosts (a
# fresh one per scenario), with the traefik role in front:
#   refusals  invalid settings refused before any change (each required
#             secret and owner setting missing, role-owned keys in n8n_env,
#             a key without a value or a bad name in it, a version that is
#             not 2.X.Y or older than 2.17.0, PostgreSQL older than 18, no
#             host name); nothing under /opt/n8n afterwards
#   install   a failed install (n8n does not start) that stops the stack
#             and that every later run refuses until it is removed as its
#             message says; then a fresh install (verify.yml: containers,
#             environment and mounts, the owner's login through Traefik, the
#             owner locked against changes through the API, a workflow with a
#             Webhook node created and activated through the API that answers
#             its production webhook, a second workflow that writes a file
#             below /files, which is then on the host in the data directory,
#             a $ reaching the container verbatim, the compose file 0600, the
#             key's fingerprint, no published port); a new owner password as a reconfigure (the old one no
#             longer logs in, the new one does); a run without changes that
#             fails on a stopped container; a changed n8n_db_password refused
#             before any change, a compose file that is not YAML refused
#             without a line of it in the output, and the new password taken
#             once the database has it (ALTER USER, as the refusal says)
#   router    the UI and the public endpoints on their own routers: with a
#             middleware that denies everything on the UI, /, /rest/ and
#             /api/v1/ are denied by Traefik while /webhook/ and /form/ still
#             reach n8n; with n8n_traefik_public_api /api/v1/ reaches n8n too
#             (401 without a key); with the middleware on the public router
#             only, the reverse
#   queue     an install in queue mode with one worker (verify.yml: Valkey
#             without a volume or bind, the workers with the main instance's
#             image and environment, all healthy); the production webhook
#             answers through the main instance and its execution runs on the
#             worker (the main instance's log enqueues it, the worker's log
#             starts it), and so does the workflow that writes a file below
#             /files, which is then on the host; a run without changes that
#             fails on a stopped worker; two workers, then back to normal mode (no Valkey,
#             no workers), then queue mode again, each a reconfigure that
#             keeps the workflow active and its webhook answering
#   runners   queue mode with one worker and external task runners
#             (n8n_runners): a sidecar per n8n service, on the compose network
#             only and healthy; Code nodes in Python and in JavaScript behind
#             production webhooks return values computed there, run on the
#             worker, with no line of a runner that failed to start and the
#             token in no log; a second worker brings its runners, going back
#             removes them; runners off and on again, and a new token, each a
#             reconfigure that keeps the workflows active (without runners
#             Python fails); a runners image that cannot be pulled fails the
#             reconfigure before any change
#   update    an update from the last 2.46 release with the webhook workflow:
#             a new n8n_db_password with it refused before any change; a
#             backup (a dump read back in full, a copy of the n8n home, the
#             compose file) taken and the oldest pruned, the workflow still
#             active and its webhook answering; a downgrade, another
#             PostgreSQL major, a second cluster and a changed encryption key
#             refused before any change, and so is a missing fingerprint of
#             the key (with the right key or another), until it is written
#             again as the refusal says
#   queue_update
#             in queue mode with a worker and task runners: an update whose
#             runners image cannot be pulled fails with nothing stopped; a
#             failed update (the main
#             instance never healthy, so no worker of the new version
#             starts) rolled back with the worker back on the old release,
#             the workflow active and its webhook run on the worker, the
#             runners on the old release too; then the update, with the worker
#             and the runners on the new release, started only once the main
#             instance was ready, and the webhook and Python run on them
#   failed_update
#             an update to an image that exits at once: rolled back with the
#             workflow, the marker that names the failed version and blocks
#             it, and a run with another version that removes the marker; an
#             update to a release in which the owner's hash cannot be made
#             (n8n moved in the image), rolled back although it is healthy;
#             then a rollback that fails too (the previous image cannot be
#             started), whose marker refuses every version, an older one
#             before the downgrade refusal
#   rollback_stop
#             a rollback whose docker stop of a container that still runs
#             fails (a wrapper for docker on the host fakes the race): with
#             "No such container" only (it exited since docker ps) rolled
#             back as usual; with a failure without a message the rollback
#             fails and names the task, the marker recording no rollback
#   interrupted
#             updates that did not finish, with converges killed (SIGKILL to
#             their process group) at a point of an update:
#             n8n_restore_interrupted without an interrupted update refused;
#             a marker that is not YAML, lacks its keys or cannot be read (a
#             directory) refused, its copy kept; one beside update-failed of
#             the same backup removed, update-failed deciding (with
#             n8n_restore_interrupted its refusal says the variable does not
#             apply), but kept by a run that another refusal stops; killed
#             once the compose file names the new release: the marker (step
#             update, both versions, the backup, mode 0600) with its copy of
#             the compose file refuses every run, beside update-failed of
#             another update too, a copy that cannot be read fails the restore
#             with a message of its own, and n8n_restore_interrupted restores
#             the previous release with the workflow, the database (a table
#             made after the kill is gone) and the n8n home, after a restore
#             stopped while it put the home back, removing that
#             update-failed; killed during the rollback of a failed update:
#             refused and restored the same way, the run after it updating; a
#             copy that cannot be written fails the update before the backup
#             with a message of its own; in queue mode, an update that also
#             adds a worker killed once that worker runs: the restore stops
#             every worker (one of a service no compose file names too)
#             before the database comes back, and brings back only the old
#             release's worker; killed during the backup: the next run cleans
#             up and updates, removing the marker before its copy; a restore
#             that fails (the previous image cannot be started) records a
#             failed rollback and refuses every version. The refusals and
#             restores run at -vvv.
#   missing_data
#             the stack stopped and n8n_data_dir replaced by an empty
#             directory (an unmounted volume): docker compose start fails,
#             and a run without changes, a reconfigure, an update and one with
#             the marker of a failed update are each refused naming postgres,
#             home and files, creating nothing; with the data back the
#             installation runs as before
#   mountpoint
#             n8n_data_dir_mountpoint on a plain directory (or none) refused,
#             nothing created; on a tmpfs the install succeeds
# The failed install runs at -v, the install, the refusals on an
# installation and the failed update at -vvv, every other converge at -v;
# their output must not hold a test secret (nor the owner's password hash).
# Every successful converge is repeated and must change nothing (the owner's
# password hash among it).
# NOIXDEV_INFRA_N8N_TESTS selects scenarios (see the end of the file);
# NOIXDEV_INFRA_N8N_TEST_HOST and NOIXDEV_INFRA_N8N_TEST_OUT (the directory
# of the logs and image tarballs) let two runs go side by side.
# The single-quoted scripts expand inside the container, not here.
# shellcheck disable=SC2016
set -euo pipefail

here="$(cd "$(dirname "$0")" && pwd)"
tests="$(dirname "$here")"
root="$(dirname "$tests")"
host="${NOIXDEV_INFRA_N8N_TEST_HOST:-noixdev-infra-n8n-test}"
out="${NOIXDEV_INFRA_N8N_TEST_OUT:-$tests/output/n8n}"
dir=/opt/n8n
defaults="$root/roles/n8n/defaults/main.yml"
traefik_defaults="$root/roles/traefik/defaults/main.yml"

# The value of a top-level key in a YAML file: value_of <file> <key>.
value_of() { sed -n "s/^$2: *//p" "$1" 2>/dev/null || true; }
version="$(value_of "$defaults" n8n_version)"
images=(
  "$(value_of "$defaults" n8n_image):$version"
  "$(value_of "$defaults" n8n_postgres_image)"
  "$(value_of "$defaults" n8n_redis_image)"
  "$(value_of "$traefik_defaults" traefik_image)"
  "$(value_of "$traefik_defaults" traefik_socket_proxy_image)"
)
owner_email="$(value_of "$here/vars.yml" n8n_owner_email)"
owner_password="$(value_of "$here/vars.yml" n8n_owner_password)"
# The owner password and the database password the install scenario rotates
# to; a $ that compose and a shell must not expand.
rotated_owner_password='Test-owner-ro$tated-0'
rotated_db_password='test-db-ro$tated-pass-0'
# Another encryption key than the installation's, which the update scenario
# must refuse.
changed_key='test-encryption-key-$changed-00000000'
# The token of the task runners (with a $ that compose and a shell must not
# expand), the one the runners scenario rotates to, and one that is too short.
runners_token='test-runners-to$ken-0000000000000000000'
rotated_runners_token='test-runners-ro$tated-00000000000000000'
short_runners_token='test-runners-sho$rt-00000000000'
runners_on=(-e '{"n8n_runners": true}' -e "n8n_runners_auth_token=$runners_token")
# The test secrets, which no run's output may hold; the install adds the
# owner's password hash.
secrets=(
  "$(value_of "$here/vars.yml" n8n_encryption_key)"
  "$(value_of "$here/vars.yml" n8n_db_password)"
  "$owner_password"
  "$rotated_owner_password"
  "$rotated_db_password"
  "$changed_key"
  "$runners_token"
  "$rotated_runners_token"
  "$short_runners_token"
)
# The update tests: the release they install first (the last 2.46 release)
# and an image that exits at once, tagged as an n8n release of a test image.
old_version=2.46.7
busybox=busybox:1.37.0
old_images=("$(value_of "$defaults" n8n_image):$old_version" "$busybox")
# The task runners' images, loaded only by the scenarios that use them.
runners_image="$(value_of "$defaults" n8n_runners_image)"
backups="$dir/data/backups"
marker="$dir/update-failed"
# The marker of an update in progress and its copy of the compose file.
progress="$dir/update-in-progress"
progress_compose="$dir/update-in-progress.compose.yaml"
fingerprint="$dir/encryption-key.sha256"

cleanup() { [ "${KEEP:-0}" = 1 ] || docker rm -f -v "$host" >/dev/null 2>&1 || true; }
# shellcheck source=/dev/null
. "$here/../lib/suite.sh"
noix_exit_guard

mkdir -p "$out" "$tests/output/ansible_collections/noixdev"
noix_link_collection "$root" "$tests/output"
export ANSIBLE_COLLECTIONS_PATH="$tests/output:${ANSIBLE_COLLECTIONS_PATH:-$HOME/.ansible/collections}"
export ANSIBLE_HOST_KEY_CHECKING=False

fail() { echo "$*" >&2; exit 1; }
hx() { docker exec "$host" "$@"; }
play() { ansible-playbook -i "$here/inventory.yml" -e "test_host=$host" "$@"; }
# A converge that must fail; its output goes to $out/<name>.log.
play_fails() {
  local name="$1"
  shift
  if play "$@" >"$out/$name.log" 2>&1; then
    fail "converge $name succeeded but must fail"
  fi
}
# The n8n role alone (no Traefik) that must fail: role_fails <name> [extra
# vars...]; its output goes to $out/<name>.log.
role_fails() {
  local name="$1"
  shift
  play_fails "$name" "$here/converge.yml" -e converge_traefik=false "$@"
}
expect_in_log() {
  grep -qF -- "$2" "$out/$1.log" || { cat "$out/$1.log" >&2; fail "$1.log lacks: $2"; }
}
# Fails when the log is missing or empty (it would prove nothing) or holds a
# test secret, as it is, with its $ doubled (as the compose file holds it),
# or either of them up to its first quote or backslash (a quoted or escaped
# copy): expect_no_secrets <name>.
expect_no_secrets() {
  local log="$out/$1.log" secret doubled part
  [ -s "$log" ] || fail "$1.log is missing or empty, so it cannot show that no secret is in it"
  for secret in "${secrets[@]}"; do
    [ "${#secret}" -ge 8 ] || fail "a test secret is shorter than 8 characters: check vars.yml"
    doubled="${secret//\$/\$\$}"
    for part in "$secret" "${secret%%[\'\"\\\`]*}" "$doubled" "${doubled%%[\'\"\\\`]*}"; do
      if [ "${#part}" -ge 8 ] && grep -qF -- "$part" "$log"; then
        fail "$1.log holds a test secret (${part:0:4}...): $(grep -nF -- "$part" "$log" | head -n 3 | cut -c1-200)"
      fi
    done
  done
}
expect_unchanged() {
  grep -Eq 'changed=0 ' "$out/$1.log" || { cat "$out/$1.log" >&2; fail "converge $1 changed something"; }
}
expect_idempotent() {
  play "$here/converge.yml" -v "$@" >"$out/rerun.log" 2>&1 || { cat "$out/rerun.log" >&2; fail "a repeated converge failed"; }
  grep -Eq 'changed=0 +unreachable=0 +failed=0' "$out/rerun.log" || { cat "$out/rerun.log" >&2; fail "a repeated converge changed something"; }
  expect_no_secrets rerun
}
converge() {
  play "$here/converge.yml" "$@" >"$out/converge.log" 2>&1 || { tail -n 60 "$out/converge.log" >&2; fail "the converge failed"; }
}
# The containers of the compose project, running or not.
containers() { hx docker ps -aq --filter label=com.docker.compose.project=n8n; }
# The image, state and health of a service: service <name>.
service() { hx sh -c "cd $dir && docker compose ps --all --format '{{.Image}} {{.State}} {{.Health}}' $1"; }
# Waits until the n8n container is healthy again: Traefik routes to it only
# then.
wait_healthy() {
  for _ in $(seq 60); do
    [ "$(hx sh -c "cd $dir && docker compose ps --format '{{.Health}}' n8n")" = healthy ] && return 0
    sleep 3
  done
  fail "the n8n container did not become healthy: $(hx sh -c "cd $dir && docker compose ps --all")"
}
# Notes the compose file and the containers, for expect_untouched.
note_untouched() {
  compose_before="$(hx sha256sum "$dir/compose.yaml")"
  containers_before="$(containers)"
}
# Fails unless the refused run <name> changed nothing: its recap, the compose
# file and the containers since note_untouched.
expect_untouched() {
  expect_unchanged "$1"
  [ "$(hx sha256sum "$dir/compose.yaml")" = "$compose_before" ] || fail "the refused run $1 changed the compose file"
  [ "$(containers)" = "$containers_before" ] || fail "the refused run $1 created or removed containers"
}

# A fresh Docker-in-Docker host.
new_host() {
  docker rm -f -v "$host" >/dev/null 2>&1 || true
  noix_cache_run=() && noix_cache_array noix_cache_run noix_cache_run_args
  noix_cache_dind=() && noix_cache_array noix_cache_dind noix_cache_dind_args
  docker run -d --privileged --name "$host" ${noix_cache_run[@]+"${noix_cache_run[@]}"} docker:29-dind ${noix_cache_dind[@]+"${noix_cache_dind[@]}"} >/dev/null
  until hx docker info >/dev/null 2>&1; do sleep 1; done
  # Retried: the host's first DNS lookups fail now and then.
  for _ in 1 2 3; do hx apk add --no-cache python3 curl >/dev/null && return 0; sleep 3; done
  fail "cannot install python3 and curl on the test host"
}
# Loads images into the host, pulled and saved once per set of images:
# load_set <image...>.
load_set() {
  local image key tarball
  key="$(printf '%s\n' "$@" | cksum | cut -d' ' -f1)"
  tarball="$out/images-$key.tar"
  if [ ! -s "$tarball" ]; then
    for image in "$@"; do docker pull -q "$image" >/dev/null; done
    docker save -o "$tarball" "$@"
  fi
  docker exec -i "$host" docker load <"$tarball" >/dev/null
}
# Loads the role's and Traefik's images into the host.
load_images() {
  local image
  for image in "${images[@]}"; do
    case "$image" in
      "" | :* | *:) fail "an image is missing in $defaults or $traefik_defaults" ;;
    esac
  done
  load_set "${images[@]}"
}
# A request through Traefik: prints the body, then the status on a line of
# its own. request <path> [curl options...].
request() {
  local path="$1"
  shift
  hx curl -s -H 'Host: n8n.test' -w '\n%{http_code}' "$@" "http://127.0.0.1$path"
}
# expect_answer <status> <body text> <path> [curl options...]: the status
# and a body that holds the text.
expect_answer() {
  local status="$1" text="$2" path="$3" answer
  shift 3
  answer="$(request "$path" "$@")"
  { [ "${answer##*$'\n'}" = "$status" ] && [[ "${answer%$'\n'*}" == *"$text"* ]]; } \
    || fail "$path answered ${answer##*$'\n'} ($(printf '%s' "${answer%$'\n'*}" | head -c 200)), not $status with: $text"
}
# Traefik's own 403 of the ipAllowList middleware: the body is Forbidden.
expect_denied() {
  local answer
  answer="$(request "$@")"
  [ "$answer" = $'Forbidden\n403' ] || fail "$1 was not denied by Traefik: ${answer##*$'\n'} $(printf '%s' "${answer%$'\n'*}" | head -c 200)"
}
# Fails when Traefik denies the path: n8n answered it, whatever it said.
expect_reaches_n8n() {
  local answer
  answer="$(request "$@")"
  { [ "${answer##*$'\n'}" != 403 ] && [ "${answer##*$'\n'}" != 000 ]; } \
    || fail "$1 did not reach n8n: ${answer##*$'\n'} $(printf '%s' "${answer%$'\n'*}" | head -c 200)"
}
# Waits until Traefik denies the path (it reads new labels within seconds).
wait_denied() {
  for _ in $(seq 30); do
    [ "$(request "$@")" = $'Forbidden\n403' ] && return 0
    sleep 1
  done
  expect_denied "$@"
}
# The status of the owner's login through Traefik with a password; the
# password goes through stdin, not a command line. login_status <password>.
login_status() {
  printf '{"emailOrLdapLoginId": "%s", "password": "%s"}' "$owner_email" "$1" \
    | docker exec -i "$host" curl -s -o /dev/null -w '%{http_code}' -H 'Host: n8n.test' \
      -H 'Content-Type: application/json' -H 'browser-id: noix-test' --data-binary @- http://127.0.0.1/rest/login
}
# Waits until Traefik routes the login to n8n (a new container after a
# reconfigure) and fails unless it answers the status: expect_login <status>
# <password>.
expect_login() {
  local status
  for _ in $(seq 30); do
    status="$(login_status "$2")"
    [ "$status" = "$1" ] && return 0
    case "$status" in 401 | 200) break ;; esac
    sleep 2
  done
  fail "the owner's login answered $status, not $1"
}
# Adds the owner's password hash of the installation to the secrets: no log
# may hold it either.
note_owner_hash() {
  local owner_hash
  owner_hash="$(hx sh -c "cd $dir && docker compose exec -T n8n printenv N8N_INSTANCE_OWNER_PASSWORD_HASH")"
  [[ "$owner_hash" == '$2b$10$'* ]] || fail "the n8n container has no bcrypt owner hash"
  secrets+=("$owner_hash")
}
# Sets the password of the database user n8n, as the refusal of a changed
# n8n_db_password says, over the local socket and through stdin:
# set_db_password <password>.
set_db_password() {
  local quote="'"
  printf "ALTER USER n8n PASSWORD '%s';\n" "${1//$quote/$quote$quote}" \
    | docker exec -i "$host" sh -c "cd $dir && docker compose exec -T db psql -q -U n8n -d postgres -v ON_ERROR_STOP=1" \
    || fail "cannot set the password of the database user"
}
# The id of the database container.
db_id() { hx sh -c "cd $dir && docker compose ps --quiet db"; }
# Runs SQL from the argument in n8n's database (the local socket needs no
# password) and prints the rows unaligned: sql <statement>.
sql() {
  printf '%s\n' "$1" \
    | docker exec -i "$host" sh -c "cd $dir && docker compose exec -T db psql -q -U n8n -d n8n -tA -v ON_ERROR_STOP=1"
}
# The log of a compose service: logs <service>.
logs() { hx sh -c "cd $dir && docker compose logs --no-color --no-log-prefix $1"; }
# Fails unless the services of the compose project are exactly these:
# expect_services <service...>.
expect_services() {
  local found
  found="$(hx sh -c "cd $dir && docker compose ps --all --format '{{.Service}}'" | sort | tr '\n' ' ')"
  [ "$found" = "$(printf '%s\n' "$@" | sort | tr '\n' ' ')" ] || fail "the services are $found, not $*"
}
# Fails unless the webhook workflow is active, as the database records it
# (no login: n8n allows five a minute).
expect_workflow_active() {
  local active
  active="$(sql "SELECT active FROM workflow_entity WHERE name = 'noix-test'")"
  [ "$active" = t ] || fail "the webhook workflow is not active: '$active'"
}
# Calls the production webhook and fails unless it answers and its
# execution ran on one of the workers: expect_ran_on_worker <worker
# service...>.
expect_ran_on_worker() {
  expect_answer 200 '"ok":true' /webhook/noix-test -X POST
  expect_last_execution_on_worker "$@"
}
# Fails unless the newest execution ran on one of the workers: the main
# instance's log enqueues it and a worker's log starts it. The logs are read
# in full first: grep -q in a pipe would end docker's output with SIGPIPE,
# which pipefail turns into a failure. expect_last_execution_on_worker
# <worker service...>.
expect_last_execution_on_worker() {
  local id worker log
  id="$(sql 'SELECT max(id) FROM execution_entity')"
  [ -n "$id" ] || fail "the webhook left no execution in the database"
  log="$(logs n8n)"
  grep -qF "Enqueued execution $id (job" <<<"$log" || fail "the main instance did not enqueue execution $id"
  for _ in $(seq 10); do
    for worker in "$@"; do
      log="$(logs "$worker")"
      grep -qF "Worker started execution $id (job" <<<"$log" && return 0
    done
    sleep 1
  done
  fail "no worker of $* started execution $id"
}
# The error messages in the data of the newest execution, for a failure.
last_execution_error() {
  local data
  data="$(sql 'SELECT data FROM execution_data ORDER BY "executionId" DESC LIMIT 1')"
  grep -oE '"[^"]*(not allowed|rror)[^"]*"' <<<"$data" | head -n 3 | tr '\n' ' '
}
# Calls the webhook of the files workflow (verify.yml) and fails unless n8n
# answers and the file it wrote below /files is in n8n_data_dir/files on the
# host with the text sent; with workers, unless one of them ran it:
# expect_file_written [worker service...].
expect_file_written() {
  local name answer
  name="noix-file-$(date +%s)-$RANDOM"
  # n8n registers the webhook within seconds of the activation.
  for _ in $(seq 15); do
    answer="$(request /webhook/noix-files -X POST -H 'Content-Type: application/json' \
      --data "{\"name\": \"$name\", \"text\": \"written by n8n\"}")"
    [ "${answer##*$'\n'}" = 404 ] || break
    sleep 2
  done
  [ "${answer##*$'\n'}" = 200 ] || fail "the files webhook answered ${answer##*$'\n'}: $(printf '%s' "${answer%$'\n'*}" | head -c 300) ($(last_execution_error))"
  [ "$(hx cat "$dir/data/files/$name.txt" 2>/dev/null)" = "written by n8n" ] \
    || fail "n8n did not write $dir/data/files/$name.txt: $(hx ls -la "$dir/data/files")"
  [ "$#" = 0 ] || expect_last_execution_on_worker "$@"
}
# Fails unless the Valkey container has no mount at all (no volume, no
# bind): it keeps the queue in memory only.
expect_redis_without_mounts() {
  local mounts
  mounts="$(hx sh -c "docker inspect --format '{{json .Mounts}}' \$(cd $dir && docker compose ps --quiet redis)")"
  [ "$mounts" = '[]' ] || fail "the redis service has mounts: $mounts"
}

# A failed update of the installation on the test host: to the new release of
# a test image that exits at once, which fails fast (30 seconds), while the
# rollback has the time a slow start of the previous release may need.
# failed_update <log> [converge options...].
failed_update() {
  local name="$1"
  shift
  hx docker tag "$busybox" "test.invalid/n8n:$version"
  play_fails "$name" "$here/converge.yml" "$@" -e n8n_image=test.invalid/n8n -e n8n_health_timeout=30 \
    -e n8n_rollback_timeout=300
  expect_rolled_back "$name"
}
# Fails unless the failed update <log> rolled back to the old release: its
# message, n8n healthy with the old image, the workflow active, and the
# marker that names the failed version, the old one and the backup (sets
# backup).
expect_rolled_back() {
  expect_in_log "$1" "update from $old_version to $version in $dir failed, rolled back to $old_version"
  expect_no_secrets "$1"
  [ "$(service n8n)" = "${old_images[0]} running healthy" ] || fail "n8n after the rollback: $(service n8n)"
  hx grep -qx "failed_version: $version" "$marker" || fail "the marker does not name $version: $(hx cat "$marker")"
  hx grep -qx "rolled_back_to: $old_version" "$marker" || fail "the marker does not name $old_version: $(hx cat "$marker")"
  backup="$(hx sed -n 's/^backup: //p' "$marker")"
  [ "$(hx head -c 5 "$backup/n8n.dump")" = PGDMP ] || fail "the marker's backup $backup has no dump"
  hx test -d "$backup-failed/home" || fail "the home of the failed update was not moved to $backup-failed"
  expect_no_progress "after the rollback"
  expect_workflow_active
  wait_healthy
  expect_answer 200 '"ok":true' /webhook/noix-test -X POST
}
# The fingerprint of the installation's encryption key, as the refusal of a
# missing one says to write it: from the key of the running n8n container.
write_fingerprint() {
  hx sh -c "cd $dir && (umask 077; docker compose exec -T n8n sh -c 'printf %s \"\$N8N_ENCRYPTION_KEY\" | sha256sum' | cut -d' ' -f1 >$fingerprint)"
}

# Fails unless the worker started after the main instance was ready (it
# logs that once it has migrated the database), to the second:
# expect_worker_after_main <worker>.
expect_worker_after_main() {
  local log ready started
  # Read in full first: grep -m 1 in a pipe would end docker's output with
  # SIGPIPE, which pipefail turns into a failure.
  log="$(hx sh -c "cd $dir && docker compose logs --no-color --no-log-prefix --timestamps n8n")"
  ready="$(grep -m 1 'Editor is now accessible' <<<"$log" | cut -c1-19)"
  started="$(hx sh -c "docker inspect --format '{{.State.StartedAt}}' \$(cd $dir && docker compose ps --quiet $1)" | cut -c1-19)"
  { [ -n "$ready" ] && [ -n "$started" ]; } || fail "cannot tell when n8n was ready ($ready) and $1 started ($started)"
  [[ "$started" > "$ready" || "$started" == "$ready" ]] || fail "$1 started at $started, before the main instance was ready at $ready"
}

# Waits until no Ansible module runs on the test host: one that a killed
# converge started finishes there, as on a host whose SSH session dropped.
# Five quiet seconds in a row: a docker exec sent just before the kill can
# start its module a moment later.
wait_modules() {
  local quiet=0
  for _ in $(seq 300); do
    if hx pgrep -f '[A]nsiballZ_' >/dev/null; then quiet=0; else quiet=$((quiet + 1)); fi
    [ "$quiet" -lt 5 ] || return 0
    sleep 1
  done
  fail "an Ansible module still runs on the test host after 300 seconds"
}
# A converge stopped as a dropped SSH session or a reboot stops it: run in the
# background in a process group of its own and killed with SIGKILL, the whole
# group, once the shell condition holds on the test host. play_killed <name>
# <condition> [converge options...]; its output goes to $out/<name>.log.
play_killed() {
  local name="$1" condition="$2" pid
  shift 2
  set -m
  play "$here/converge.yml" "$@" >"$out/$name.log" 2>&1 &
  pid=$!
  set +m
  for _ in $(seq 900); do
    if hx sh -c "$condition" >/dev/null 2>&1; then
      kill -9 -- "-$pid"
      wait "$pid" || true
      wait_modules
      return 0
    fi
    if ! kill -0 "$pid" 2>/dev/null; then
      wait "$pid" || true
      tail -n 40 "$out/$name.log" >&2
      fail "converge $name ended before it was killed at: $condition"
    fi
    sleep 0.5
  done
  kill -9 -- "-$pid" 2>/dev/null || true
  wait "$pid" || true
  fail "converge $name did not reach within the wait: $condition"
}
# Fails when the marker of an update in progress or its copy is left:
# expect_no_progress <when>.
expect_no_progress() {
  local file
  for file in "$progress" "$progress_compose"; do
    hx test ! -e "$file" || fail "$file is left $1"
  done
}

# The scenarios, run by the loop at the end.
test_refusals() {
  echo "== invalid settings must be refused before any change"
  new_host
  local name
  for name in n8n_encryption_key n8n_db_password n8n_owner_email n8n_owner_first_name n8n_owner_last_name n8n_owner_password; do
    role_fails "missing-$name" -e "$name="
    expect_in_log "missing-$name" "$name is required"
  done
  role_fails bad-email -e n8n_owner_email=owner
  expect_in_log bad-email "n8n_owner_email is required"
  role_fails no-hostname -e n8n_hostname=
  expect_in_log no-hostname n8n_hostname
  role_fails owned-env -e '{"n8n_env": {"EXECUTIONS_MODE": "queue"}}'
  expect_in_log owned-env n8n_env
  expect_in_log owned-env "the role sets these itself: EXECUTIONS_MODE"
  role_fails owned-env-prefix -e '{"n8n_env": {"DB_POSTGRESDB_HOST": "x", "QUEUE_BULL_REDIS_HOST": "y"}}'
  expect_in_log owned-env-prefix "DB_POSTGRESDB_HOST, QUEUE_BULL_REDIS_HOST"
  role_fails owned-env-owner -e '{"n8n_env": {"N8N_INSTANCE_OWNER_PASSWORD_HASH": "x", "N8N_ENCRYPTION_KEY": "y"}}'
  expect_in_log owned-env-owner "N8N_ENCRYPTION_KEY, N8N_INSTANCE_OWNER_PASSWORD_HASH"
  role_fails owned-env-url -e '{"n8n_env": {"WEBHOOK_URL": "http://x.test/", "N8N_USER_FOLDER": "/tmp"}}'
  expect_in_log owned-env-url "N8N_USER_FOLDER, WEBHOOK_URL"
  role_fails env-key -e '{"n8n_env": {"lower": "x"}}'
  expect_in_log env-key n8n_env
  # A key left empty in YAML would reach n8n as the text None.
  role_fails env-null -e '{"n8n_env": {"NOIX_EMPTY": null}}'
  expect_in_log env-null "n8n_env has no value for NOIX_EMPTY"
  # The stop grace period is derived from it.
  role_fails shutdown-timeout -e '{"n8n_env": {"N8N_GRACEFUL_SHUTDOWN_TIMEOUT": "soon"}}'
  expect_in_log shutdown-timeout "n8n_env N8N_GRACEFUL_SHUTDOWN_TIMEOUT must be a whole number of seconds"
  # External task runners: the token, the keys the role sets itself.
  role_fails runners-no-token -e '{"n8n_runners": true}'
  expect_in_log runners-no-token "n8n_runners_auth_token is required"
  role_fails runners-short-token -vvv -e '{"n8n_runners": true}' -e "n8n_runners_auth_token=$short_runners_token"
  expect_in_log runners-short-token "n8n_runners_auth_token must be at least 32 characters"
  expect_no_secrets runners-short-token
  for name in N8N_RUNNERS_AUTH_TOKEN N8N_RUNNERS_LAUNCHER_HEALTH_CHECK_PORT N8N_RUNNERS_TASK_BROKER_URI; do
    role_fails "runners-env-$name" "${runners_on[@]}" -e "{\"n8n_runners_env\": {\"$name\": \"x\"}}"
    expect_in_log "runners-env-$name" "n8n_runners_env keys must be environment variable names"
    expect_in_log "runners-env-$name" "the role sets these itself: $name"
  done
  for name in N8N_RUNNERS_AUTH_TOKEN N8N_RUNNERS_BROKER_LISTEN_ADDRESS N8N_RUNNERS_BROKER_PORT N8N_RUNNERS_MODE; do
    role_fails "runners-n8n-env-$name" "${runners_on[@]}" -e "{\"n8n_env\": {\"$name\": \"x\"}}"
    expect_in_log "runners-n8n-env-$name" "the role sets these itself: $name"
  done
  role_fails runners-env-key "${runners_on[@]}" -e '{"n8n_runners_env": {"lower": "x"}}'
  expect_in_log runners-env-key "n8n_runners_env keys must be environment variable names"
  role_fails runners-env-null "${runners_on[@]}" -e '{"n8n_runners_env": {"NOIX_EMPTY": null}}'
  expect_in_log runners-env-null "n8n_runners_env has no value for NOIX_EMPTY"
  expect_unchanged runners-env-null
  # Before 2.17.0 n8n does not take the owner from the environment.
  role_fails v2-16 -e n8n_version=2.16.0
  expect_in_log v2-16 "n8n_version 2.16.0"
  role_fails v1 -e n8n_version=1.123.96
  expect_in_log v1 "n8n_version 1.123.96"
  role_fails v-prefix -e n8n_version=v2.47.7
  expect_in_log v-prefix "n8n_version v2.47.7"
  role_fails postgres-17 -e n8n_postgres_image=docker.io/library/postgres:17
  expect_in_log postgres-17 "PostgreSQL 18 or newer"
  expect_in_log postgres-17 "n8n_postgres_image docker.io/library/postgres:17 is PostgreSQL 17"
  expect_unchanged postgres-17
  hx test ! -e "$dir" || fail "n8n touched the host before refusing its settings: $(hx find "$dir" | head)"
}

test_install() {
  echo "== a failed install must stop the stack and be refused until it is removed"
  new_host
  load_images
  # Node refuses to start with an unknown option in NODE_OPTIONS: the
  # database runs, n8n never becomes healthy.
  play_fails install-failed "$here/converge.yml" -v -e n8n_health_timeout=20 \
    -e '{"n8n_env": {"NODE_OPTIONS": "--noix-unknown-option"}}'
  expect_in_log install-failed "The install of n8n $version in $dir failed (Fail when n8n is not healthy:"
  expect_in_log install-failed "check that nothing in it is worth keeping"
  expect_in_log install-failed "docker compose down in $dir"
  expect_in_log install-failed "remove $dir/compose.yaml, $dir/encryption-key.sha256, $dir/install-incomplete"
  expect_in_log install-failed "the subdirectories postgres, home and files of $dir/data"
  expect_no_secrets install-failed
  hx test -e "$dir/install-incomplete" || fail "the failed install left no marker"
  [ -z "$(hx docker ps -q --filter label=com.docker.compose.project=n8n)" ] \
    || fail "the failed install left containers running: $(hx docker ps --format '{{.Names}}' --filter label=com.docker.compose.project=n8n)"
  note_untouched
  play_fails install-incomplete "$here/converge.yml"
  expect_in_log install-incomplete "$dir/install-incomplete exists"
  expect_in_log install-incomplete "docker compose down in $dir"
  expect_untouched install-incomplete
  # As the message says; the install then starts afresh.
  hx sh -c "cd $dir && docker compose down" >/dev/null 2>&1
  hx rm -rf "$dir"

  echo "== install"
  converge -vvv
  expect_no_secrets converge
  hx test ! -e "$dir/install-incomplete" || fail "the install kept its marker"
  note_owner_hash
  expect_no_secrets converge
  expect_idempotent
  play "$here/verify.yml"
  expect_file_written

  echo "== a new owner password must be a reconfigure that n8n applies"
  converge -v -e "n8n_owner_password=$rotated_owner_password"
  expect_no_secrets converge
  grep -q "reconfigure.yml" "$out/converge.log" || fail "the new owner password was not a reconfigure"
  note_owner_hash
  expect_no_secrets converge
  wait_healthy
  expect_login 401 "$owner_password"
  expect_login 200 "$rotated_owner_password"
  expect_idempotent -e "n8n_owner_password=$rotated_owner_password"

  echo "== a run without changes must fail on a stopped container and start nothing"
  hx sh -c "cd $dir && docker compose stop n8n" >/dev/null 2>&1
  play_fails stopped "$here/converge.yml" -e "n8n_owner_password=$rotated_owner_password"
  expect_in_log stopped "the services n8n are not running"
  expect_unchanged stopped
  [ -z "$(hx sh -c "cd $dir && docker compose ps --quiet n8n")" ] || fail "the run started n8n"
  hx sh -c "cd $dir && docker compose start n8n" >/dev/null 2>&1
  wait_healthy

  echo "== a changed database password must be refused before any change"
  note_untouched
  play_fails db-password "$here/converge.yml" -vvv -e "n8n_owner_password=$rotated_owner_password" \
    -e "n8n_db_password=$rotated_db_password"
  expect_in_log db-password "n8n_db_password differs from the password in $dir/compose.yaml, and the database does not take it"
  expect_in_log db-password "ALTER USER"
  expect_no_secrets db-password
  expect_untouched db-password
  [ "$(service n8n)" = "${images[0]} running healthy" ] || fail "n8n after the refused run: $(service n8n)"

  echo "== a compose file that is not YAML must be refused without showing a line of it"
  hx cp -p "$dir/compose.yaml" /root/compose.yaml
  # The line of the database password, as a hand edit could break it.
  hx sed -i 's/^\( *POSTGRES_PASSWORD: .*\)$/\1 broken/' "$dir/compose.yaml"
  note_untouched
  play_fails compose-not-yaml "$here/converge.yml" -vvv -e "n8n_owner_password=$rotated_owner_password"
  expect_in_log compose-not-yaml "$dir/compose.yaml is not YAML"
  expect_no_secrets compose-not-yaml
  expect_untouched compose-not-yaml
  if grep -qF -- "broken" "$out/compose-not-yaml.log"; then
    fail "the refusal shows a line of the compose file: $(grep -nF -- broken "$out/compose-not-yaml.log" | head -n 3 | cut -c1-80)"
  fi
  hx cp -p /root/compose.yaml "$dir/compose.yaml"
  expect_idempotent -e "n8n_owner_password=$rotated_owner_password"

  echo "== a password changed in the database as the refusal says must be taken"
  set_db_password "$rotated_db_password"
  db_before="$(db_id)"
  converge -v -e "n8n_owner_password=$rotated_owner_password" -e "n8n_db_password=$rotated_db_password"
  expect_no_secrets converge
  grep -q "reconfigure.yml" "$out/converge.log" || fail "the new database password was not a reconfigure"
  [ "$(service n8n)" = "${images[0]} running healthy" ] || fail "n8n after the new password: $(service n8n)"
  [ "$(db_id)" != "$db_before" ] || fail "the database container still has the old password in its environment"
  expect_login 200 "$rotated_owner_password"
  expect_idempotent -e "n8n_owner_password=$rotated_owner_password" -e "n8n_db_password=$rotated_db_password"
}

test_router() {
  if ! hx test -e "$dir/compose.yaml" 2>/dev/null; then
    echo "== install for the router tests"
    new_host
    load_images
    converge
    play "$here/verify.yml"
  fi
  # The settings the install scenario left, when it ran before.
  local settings=()
  [ "$(hx sh -c "cd $dir && docker compose exec -T n8n printenv DB_POSTGRESDB_PASSWORD")" != "$rotated_db_password" ] \
    || settings=(-e "n8n_owner_password=$rotated_owner_password" -e "n8n_db_password=$rotated_db_password")
  converge -v ${settings[@]+"${settings[@]}"}
  wait_healthy
  expect_answer 200 '"ok":true' /webhook/noix-test -X POST

  echo "== a middleware on the UI must leave the public endpoints to n8n"
  converge -vvv ${settings[@]+"${settings[@]}"} -e '{"n8n_traefik_middlewares": ["deny@file"]}'
  expect_no_secrets converge
  grep -q "reconfigure.yml" "$out/converge.log" || fail "the changed middlewares were not a reconfigure"
  expect_idempotent ${settings[@]+"${settings[@]}"} -e '{"n8n_traefik_middlewares": ["deny@file"]}'
  wait_healthy
  wait_denied /
  expect_denied /rest/login -X POST
  expect_denied /api/v1/workflows
  expect_answer 200 '"ok":true' /webhook/noix-test -X POST
  expect_reaches_n8n /webhook-test/noix-test -X POST
  expect_reaches_n8n /form/x
  expect_reaches_n8n /form-test/x
  expect_reaches_n8n /mcp/x

  echo "== n8n_traefik_public_api must put /api/v1/ on the public router"
  converge -v ${settings[@]+"${settings[@]}"} -e '{"n8n_traefik_middlewares": ["deny@file"], "n8n_traefik_public_api": true}'
  expect_no_secrets converge
  for _ in $(seq 30); do
    [ "$(request /api/v1/workflows -o /dev/null)" = $'\n401' ] && break
    sleep 1
  done
  # n8n's own 401 without an API key.
  expect_answer 401 '"message":"Unauthorized"' /api/v1/workflows
  expect_denied /
  expect_answer 200 '"ok":true' /webhook/noix-test -X POST
  expect_idempotent ${settings[@]+"${settings[@]}"} -e '{"n8n_traefik_middlewares": ["deny@file"], "n8n_traefik_public_api": true}'

  echo "== a middleware on the public router must leave the UI alone"
  converge -v ${settings[@]+"${settings[@]}"} -e '{"n8n_traefik_webhook_middlewares": ["deny@file"]}'
  wait_healthy
  wait_denied /webhook/noix-test -X POST
  expect_denied /form/x
  expect_answer 401 '"message":"Unauthorized"' /api/v1/workflows
  expect_reaches_n8n /
  expect_reaches_n8n /rest/login -X POST

  echo "== without middlewares everything must reach n8n again"
  converge -v ${settings[@]+"${settings[@]}"}
  wait_healthy
  for _ in $(seq 30); do
    [ "$(request /webhook/noix-test -o /dev/null -X POST)" = $'\n200' ] && break
    sleep 1
  done
  expect_answer 200 '"ok":true' /webhook/noix-test -X POST
  expect_reaches_n8n /
  expect_idempotent ${settings[@]+"${settings[@]}"}
}

test_queue() {
  echo "== queue mode: the webhook's execution must run on the worker"
  new_host
  load_images
  converge -vvv -e n8n_workers=1
  expect_no_secrets converge
  note_owner_hash
  expect_no_secrets converge
  expect_idempotent -e n8n_workers=1
  expect_services db n8n redis worker-1
  expect_redis_without_mounts
  # Creates and activates the webhook workflow, which answers through the
  # main instance.
  play "$here/verify.yml" -e n8n_workers=1
  expect_ran_on_worker worker-1
  expect_file_written worker-1

  echo "== a run without changes must fail on a stopped worker and start nothing"
  hx sh -c "cd $dir && docker compose stop worker-1" >/dev/null 2>&1
  play_fails worker-stopped "$here/converge.yml" -e n8n_workers=1
  expect_in_log worker-stopped "the services worker-1 are not running"
  expect_unchanged worker-stopped
  [ -z "$(hx sh -c "cd $dir && docker compose ps --quiet worker-1")" ] || fail "the run started the worker"
  hx sh -c "cd $dir && docker compose start worker-1" >/dev/null 2>&1

  echo "== a second worker must be a reconfigure"
  converge -v -e n8n_workers=2
  expect_no_secrets converge
  grep -q "reconfigure.yml" "$out/converge.log" || fail "the second worker was not a reconfigure"
  expect_idempotent -e n8n_workers=2
  expect_services db n8n redis worker-1 worker-2
  expect_redis_without_mounts
  wait_healthy
  play "$here/verify.yml" -e n8n_workers=2
  expect_workflow_active
  expect_ran_on_worker worker-1 worker-2

  echo "== back to normal mode: no Valkey, no workers, the workflow still active"
  converge -v -e n8n_workers=0
  expect_no_secrets converge
  grep -q "reconfigure.yml" "$out/converge.log" || fail "normal mode was not a reconfigure"
  expect_idempotent -e n8n_workers=0
  expect_services db n8n
  wait_healthy
  expect_workflow_active
  play "$here/verify.yml" -e n8n_workers=0

  echo "== queue mode again: the workflow still active, its execution on the worker"
  converge -v -e n8n_workers=1
  expect_no_secrets converge
  grep -q "reconfigure.yml" "$out/converge.log" || fail "queue mode was not a reconfigure"
  expect_idempotent -e n8n_workers=1
  expect_services db n8n redis worker-1
  wait_healthy
  expect_workflow_active
  expect_ran_on_worker worker-1
}

# Calls the webhook of a Code node workflow (verify.yml) and fails unless it
# answers the sum the node computed; with workers, unless one of them ran it:
# expect_code <noix-python|noix-js> [worker service...].
expect_code() {
  local path="$1" answer
  shift
  # n8n registers the webhook within seconds of the activation.
  for _ in $(seq 15); do
    answer="$(request "/webhook/$path" -X POST)"
    [ "${answer##*$'\n'}" = 404 ] || break
    sleep 2
  done
  { [ "${answer##*$'\n'}" = 200 ] && [[ "${answer%$'\n'*}" == *'"sum":45'* ]]; } \
    || fail "/webhook/$path answered ${answer##*$'\n'}: $(printf '%s' "${answer%$'\n'*}" | head -c 300) ($(last_execution_error))"
  [ "$#" = 0 ] || expect_last_execution_on_worker "$@"
}
# Fails when a log of these services holds the token or a runner that could
# not start: expect_runner_logs <service...>.
expect_runner_logs() {
  local service log
  for service in "$@"; do
    log="$(logs "$service")"
    [ -n "$log" ] || fail "$service has no log"
    if grep -qF "Failed to start Python task runner" <<<"$log"; then fail "$service could not start the Python task runner"; fi
    if grep -qF -e "$runners_token" -e "$rotated_runners_token" <<<"$log"; then fail "the log of $service holds the runners' token"; fi
  done
}

test_runners() {
  local queue=(-e n8n_workers=1) two=(-e n8n_workers=2) rotated
  rotated=(-e '{"n8n_runners": true}' -e "n8n_runners_auth_token=$rotated_runners_token")
  echo "== external task runners must run Python and JavaScript Code nodes on the worker"
  new_host
  load_images
  load_set "$runners_image:$version"
  converge -vvv "${queue[@]}" "${runners_on[@]}" -e '{"n8n_runners_env": {"GENERIC_TIMEZONE": "Etc/UTC", "N8N_RUNNERS_TASK_TIMEOUT": 90}}'
  expect_no_secrets converge
  note_owner_hash
  expect_no_secrets converge
  expect_idempotent "${queue[@]}" "${runners_on[@]}" -e '{"n8n_runners_env": {"GENERIC_TIMEZONE": "Etc/UTC", "N8N_RUNNERS_TASK_TIMEOUT": 90}}'
  expect_services db n8n redis worker-1 runners runners-worker-1
  play "$here/verify.yml" "${queue[@]}" "${runners_on[@]}"
  hx sh -c "cd $dir && docker compose exec -T runners printenv N8N_RUNNERS_TASK_TIMEOUT" | grep -qx 90 \
    || fail "n8n_runners_env did not reach the runners"
  expect_code noix-python worker-1
  expect_code noix-js worker-1
  expect_runner_logs n8n worker-1 runners runners-worker-1

  echo "== a runners image that cannot be pulled must fail the reconfigure before any change"
  note_untouched
  play_fails runners-pull "$here/converge.yml" -v "${queue[@]}" "${runners_on[@]}" -e n8n_runners_image=test.invalid/runners
  expect_in_log runners-pull "Pull the task runners $version"
  expect_no_secrets runners-pull
  expect_untouched runners-pull

  echo "== a second worker must bring its runners, and going back remove them"
  converge -v "${two[@]}" "${runners_on[@]}"
  expect_no_secrets converge
  grep -q "reconfigure.yml" "$out/converge.log" || fail "the second worker was not a reconfigure"
  expect_services db n8n redis worker-1 worker-2 runners runners-worker-1 runners-worker-2
  expect_idempotent "${two[@]}" "${runners_on[@]}"
  wait_healthy
  expect_code noix-python worker-1 worker-2
  converge -v "${queue[@]}" "${runners_on[@]}"
  expect_services db n8n redis worker-1 runners runners-worker-1

  echo "== a run without changes must fail on stopped runners and start nothing"
  hx sh -c "cd $dir && docker compose stop runners-worker-1" >/dev/null 2>&1
  play_fails runners-stopped "$here/converge.yml" "${queue[@]}" "${runners_on[@]}"
  expect_in_log runners-stopped "the services runners-worker-1 are not running"
  expect_unchanged runners-stopped
  hx sh -c "cd $dir && docker compose start runners-worker-1" >/dev/null 2>&1

  echo "== without the runners Python must fail and everything else run"
  converge -v "${queue[@]}"
  expect_no_secrets converge
  grep -q "reconfigure.yml" "$out/converge.log" || fail "runners off was not a reconfigure"
  expect_services db n8n redis worker-1
  expect_idempotent "${queue[@]}"
  wait_healthy
  expect_workflow_active
  expect_ran_on_worker worker-1
  [[ "$(request /webhook/noix-python -X POST)" != *'"sum":45'* ]] || fail "Python ran without the task runners"

  echo "== the runners again, then with a new token"
  converge -v "${queue[@]}" "${runners_on[@]}"
  expect_no_secrets converge
  grep -q "reconfigure.yml" "$out/converge.log" || fail "runners on was not a reconfigure"
  wait_healthy
  expect_code noix-python worker-1
  converge -v "${queue[@]}" "${rotated[@]}"
  expect_no_secrets converge
  grep -q "reconfigure.yml" "$out/converge.log" || fail "the new token was not a reconfigure"
  expect_idempotent "${queue[@]}" "${rotated[@]}"
  wait_healthy
  expect_code noix-python worker-1
  expect_code noix-js worker-1
  expect_runner_logs n8n worker-1 runners runners-worker-1
}

test_update() {
  echo "== an update must take a dump and a copy of the home and prune the oldest backups"
  new_host
  load_images
  load_set "${old_images[@]}"
  converge -e "n8n_version=$old_version"
  # Creates and activates the webhook workflow on the old release.
  play "$here/verify.yml"
  # Older backups; with the new one there are four, and three are kept.
  hx mkdir -p "$backups/20200101T000000Z-2.40.0" "$backups/20200101T000001Z-2.40.0" "$backups/20200101T000002Z-2.40.0"
  # A new password with a new version: refused before the update, which would
  # fail on it and roll back.
  note_untouched
  play_fails update-db-password "$here/converge.yml" -v -e "n8n_db_password=$rotated_db_password"
  expect_in_log update-db-password "n8n_db_password differs from the password in $dir/compose.yaml, and the database does not take it"
  expect_no_secrets update-db-password
  expect_untouched update-db-password
  hx test ! -e "$marker" || fail "the refused update wrote the marker"
  [ "$(service n8n)" = "${old_images[0]} running healthy" ] || fail "n8n after the refused update: $(service n8n)"
  converge -v
  expect_no_secrets converge
  grep -q "update.yml" "$out/converge.log" || fail "the new version was not an update"
  [ "$(service n8n)" = "${images[0]} running healthy" ] || fail "n8n after the update: $(service n8n)"
  expect_no_progress "after the update"
  backup="$(hx sh -c "ls -d $backups/*-$old_version")"
  [ "$(printf '%s\n' "$backup" | wc -l | tr -d ' ')" = 1 ] || fail "not one backup of $old_version: $backup"
  [ "$(hx head -c 5 "$backup/n8n.dump")" = PGDMP ] || fail "the backup $backup has no dump in pg_dump's custom format"
  [ "$(hx stat -c %s "$backup/n8n.dump")" -gt 10000 ] || fail "the dump in $backup is too small to hold n8n's database"
  [ -n "$(hx ls -A "$backup/home")" ] || fail "the backup $backup has no copy of the n8n home"
  [ "$(hx stat -c '%u %a' "$backup/home")" = "1000 700" ] || fail "the copy of the home lost its owner or mode: $(hx stat -c '%u %a' "$backup/home")"
  [ "$(hx stat -c %a "$backup/compose.yaml")" = 600 ] || fail "the backup's compose file is not 0600"
  hx grep -q "n8n:$old_version" "$backup/compose.yaml" || fail "the backup's compose file is not the one of $old_version"
  hx test ! -e "$backups/20200101T000000Z-2.40.0" || fail "the oldest backup was not pruned"
  [ "$(hx ls "$backups" | wc -l | tr -d ' ')" = 3 ] || fail "the backups are not the newest three: $(hx ls "$backups")"
  wait_healthy
  expect_workflow_active
  expect_answer 200 '"ok":true' /webhook/noix-test -X POST
  expect_idempotent
  play "$here/verify.yml"

  echo "== a downgrade, another PostgreSQL major and a second cluster must be refused before any change"
  note_untouched
  play_fails downgrade "$here/converge.yml" -e "n8n_version=$old_version"
  expect_in_log downgrade "n8n_version $old_version is lower than the installed version $version"
  expect_untouched downgrade
  play_fails postgres-major "$here/converge.yml" -e n8n_postgres_image=docker.io/library/postgres:19
  expect_in_log postgres-major "docker.io/library/postgres:19 is PostgreSQL 19, but the database"
  expect_in_log postgres-major "is PostgreSQL 18"
  expect_untouched postgres-major
  # An old cluster next to the current one, as a copy-mode pg_upgrade leaves it.
  hx sh -c "mkdir -p $dir/data/postgres/17/docker && echo 17 >$dir/data/postgres/17/docker/PG_VERSION"
  play_fails postgres-clusters "$here/converge.yml"
  expect_in_log postgres-clusters "more than one PostgreSQL cluster"
  expect_in_log postgres-clusters "$dir/data/postgres/17/docker/PG_VERSION (PostgreSQL 17)"
  expect_in_log postgres-clusters "$dir/data/postgres/18/docker/PG_VERSION (PostgreSQL 18)"
  expect_untouched postgres-clusters
  hx rm -r "$dir/data/postgres/17"

  echo "== a changed encryption key must be refused before any change"
  play_fails key-changed "$here/converge.yml" -vvv -e "n8n_encryption_key=$changed_key"
  expect_in_log key-changed "n8n_encryption_key is not the key of the installation in $dir"
  expect_in_log key-changed "$fingerprint"
  expect_no_secrets key-changed
  expect_untouched key-changed

  echo "== a missing fingerprint of the key must be refused, with the right key or another"
  hx cp -p "$fingerprint" /root/encryption-key.sha256
  hx rm "$fingerprint"
  play_fails key-unrecorded "$here/converge.yml" -vvv -e "n8n_encryption_key=$changed_key"
  expect_in_log key-unrecorded "$fingerprint does not exist"
  expect_no_secrets key-unrecorded
  expect_untouched key-unrecorded
  hx test ! -e "$fingerprint" || fail "the refused run wrote the fingerprint"
  play_fails key-unrecorded-same "$here/converge.yml"
  expect_in_log key-unrecorded-same "$fingerprint does not exist"
  expect_untouched key-unrecorded-same
  hx test ! -e "$fingerprint" || fail "the refused run wrote the fingerprint"
  # As the refusal says; the fingerprint is then the one install wrote.
  expect_in_log key-unrecorded-same "sha256sum"
  write_fingerprint
  [ "$(hx cat "$fingerprint")" = "$(hx cat /root/encryption-key.sha256)" ] \
    || fail "the fingerprint written as the refusal says is not the one of the installation's key"
  [ "$(hx stat -c %a "$fingerprint")" = 600 ] || fail "the fingerprint written as the refusal says is not 0600"
  play_fails key-changed-again "$here/converge.yml" -e "n8n_encryption_key=$changed_key"
  expect_in_log key-changed-again "n8n_encryption_key is not the key of the installation in $dir"
  expect_untouched key-changed-again
  expect_idempotent
  [ "$(service n8n)" = "${images[0]} running healthy" ] || fail "n8n after the refusals: $(service n8n)"
}

test_queue_update() {
  echo "== a failed update in queue mode must roll back the main instance and the worker"
  new_host
  load_images
  load_set "${old_images[@]}"
  load_set "$runners_image:$old_version" "$runners_image:$version"
  local queue=(-e n8n_workers=1 "${runners_on[@]}") service
  converge -e "n8n_version=$old_version" "${queue[@]}"
  expect_worker_after_main worker-1
  play "$here/verify.yml" "${queue[@]}"
  expect_ran_on_worker worker-1
  expect_code noix-python worker-1
  note_untouched
  play_fails update-runners-pull "$here/converge.yml" -v "${queue[@]}" -e n8n_runners_image=test.invalid/runners
  expect_in_log update-runners-pull "failed before anything changed"
  expect_no_secrets update-runners-pull
  [ "$(hx sha256sum "$dir/compose.yaml")" = "$compose_before" ] || fail "the failed pull changed the compose file"
  [ "$(containers)" = "$containers_before" ] || fail "the failed pull recreated containers"
  expect_no_progress "after the failed pull"
  failed_update update-failed-queue -v "${queue[@]}"
  for service in runners runners-worker-1; do
    [ "$(service "$service")" = "$runners_image:$old_version running healthy" ] || fail "$service after the rollback: $(service "$service")"
  done
  [ "$(service worker-1)" = "${old_images[0]} running healthy" ] || fail "worker-1 after the rollback: $(service worker-1)"
  expect_services db n8n redis worker-1 runners runners-worker-1
  expect_ran_on_worker worker-1
  expect_code noix-python worker-1
  hx rm "$marker"

  echo "== an update in queue mode must start the worker on the new release after the main instance"
  converge -v "${queue[@]}"
  expect_no_secrets converge
  grep -q "update.yml" "$out/converge.log" || fail "the new version in queue mode was not an update"
  [ "$(service n8n)" = "${images[0]} running healthy" ] || fail "n8n after the update: $(service n8n)"
  [ "$(service worker-1)" = "${images[0]} running healthy" ] || fail "worker-1 after the update: $(service worker-1)"
  for service in runners runners-worker-1; do
    [ "$(service "$service")" = "$runners_image:$version running healthy" ] || fail "$service after the update: $(service "$service")"
    expect_worker_after_main "$service"
  done
  expect_services db n8n redis worker-1 runners runners-worker-1
  expect_worker_after_main worker-1
  # The newest backup, beside the one of the failed update.
  backup="$(hx sh -c "ls -d $backups/*-$old_version | tail -n 1")"
  [ "$(hx head -c 5 "$backup/n8n.dump")" = PGDMP ] || fail "the backup $backup has no dump"
  wait_healthy
  expect_workflow_active
  expect_ran_on_worker worker-1
  expect_code noix-python worker-1
  expect_runner_logs n8n worker-1 runners runners-worker-1
  expect_idempotent "${queue[@]}"
  play "$here/verify.yml" "${queue[@]}"
}

test_failed_update() {
  echo "== a failed update must roll back and block the failed version"
  new_host
  load_images
  load_set "${old_images[@]}"
  converge -e "n8n_version=$old_version"
  play "$here/verify.yml"
  failed_update update-failed -vvv
  expect_in_log update-failed "the home of the failed attempt is in $backup-failed. It does not try $version again"

  echo "== a run with the failed version must change nothing"
  note_untouched
  play_fails update-blocked "$here/converge.yml"
  expect_in_log update-blocked "$marker exists: the n8n update to $version failed"
  expect_in_log update-blocked "rolled back to $old_version"
  expect_untouched update-blocked

  echo "== a run with another version must remove the marker"
  converge -e "n8n_version=$old_version"
  hx test ! -e "$marker" || fail "a successful run with $old_version kept the marker"
  expect_idempotent -e "n8n_version=$old_version"

  echo "== an update to a release in which the owner's hash cannot be made must roll back"
  # n8n moved in the image (its command a script that starts it there): it
  # runs and is healthy, but the owner's hash, which every later run makes
  # in it, cannot find bcryptjs.
  docker exec -i "$host" docker build -q -t "test.invalid/n8n:$version" - >/dev/null <<DOCKERFILE
FROM ${images[0]}
USER root
RUN mv /usr/local/lib/node_modules/n8n /usr/local/lib/node_modules/n8n-moved \
  && rm /usr/local/bin/n8n \
  && printf '#!/bin/sh\\nexec node /usr/local/lib/node_modules/n8n-moved/bin/n8n "\$@"\\n' >/usr/local/bin/n8n \
  && chmod 755 /usr/local/bin/n8n
USER node
DOCKERFILE
  play_fails update-hash "$here/converge.yml" -v -e n8n_image=test.invalid/n8n -e n8n_rollback_timeout=300
  expect_in_log update-hash "n8n $version cannot make the owner's password hash"
  expect_rolled_back update-hash
  hx rm "$marker"

  echo "== a failed rollback must refuse every version until n8n is restored by hand"
  # The installed release under a name that is then untagged: the rollback
  # cannot start it again (no such registry), after the database was
  # recreated and loaded.
  hx docker tag "${old_images[0]}" "test.invalid/n8n:$old_version"
  converge -e "n8n_version=$old_version" -e n8n_image=test.invalid/n8n
  hx docker rmi "test.invalid/n8n:$old_version" >/dev/null
  hx docker rmi "test.invalid/n8n:$version" >/dev/null
  hx docker tag "$busybox" "test.invalid/n8n:$version"
  play_fails rollback-failed "$here/converge.yml" -v -e n8n_image=test.invalid/n8n -e n8n_health_timeout=30
  expect_in_log rollback-failed "update from $old_version to $version in $dir failed"
  expect_in_log rollback-failed "and rolling back to $old_version failed too"
  expect_in_log rollback-failed "Roll back by hand in $dir"
  expect_no_secrets rollback-failed
  hx grep -qx "failed_version: $version" "$marker" || fail "the marker does not name $version: $(hx cat "$marker")"
  hx grep -qx "rolled_back_to: null" "$marker" || fail "the marker records a rollback: $(hx cat "$marker")"
  backup="$(hx sed -n 's/^backup: //p' "$marker")"
  note_untouched
  # A newer release than the failed one: it would back up the database the
  # failed rollback left and remove the marker.
  play_fails rollback-blocked "$here/converge.yml" -e n8n_version=2.99.0
  expect_in_log rollback-blocked "$marker exists: the n8n update to $version failed"
  expect_in_log rollback-blocked "rolling back failed too"
  expect_in_log rollback-blocked "the data is in the backup $backup"
  expect_in_log rollback-blocked "The role refuses every version"
  if grep -qF -- "set n8n_version to another version" "$out/rollback-blocked.log"; then
    fail "the refusal after a failed rollback suggests another version"
  fi
  expect_untouched rollback-blocked
  hx test -e "$marker" || fail "the refused run removed the marker"
  # An older release than the compose file names: the failed rollback comes
  # before the downgrade.
  play_fails rollback-blocked-older "$here/converge.yml" -e n8n_version=2.46.0
  expect_in_log rollback-blocked-older "rolling back failed too"
  expect_in_log rollback-blocked-older "The role refuses every version"
  if grep -qF -- "is lower than the installed version" "$out/rollback-blocked-older.log"; then
    fail "the refusal after a failed rollback is the downgrade refusal"
  fi
  expect_untouched rollback-blocked-older
  hx test -e "$marker" || fail "the refused run removed the marker"
}

# A docker on the test host, ahead of the real one in the PATH, that lists
# one container of the n8n project (deadbeef) and fails its stop as the
# rollback finds a container that went away: install_stop_wrapper <stderr
# line, or none>. Everything else runs the real docker. A real stray
# container would be removed by docker compose up --remove-orphans.
install_stop_wrapper() {
  local line="$1" stop="exit 1"
  [ "$line" = none ] || stop="echo '$line' >&2; exit 1"
  docker exec -i "$host" sh -c 'cat > /usr/local/sbin/docker && chmod +x /usr/local/sbin/docker' <<WRAPPER
#!/bin/sh
if [ "\$*" = "ps --quiet --filter label=com.docker.compose.project=n8n" ]; then
  echo deadbeef
  exit 0
fi
if [ "\$1" = stop ]; then
  $stop
fi
exec /usr/local/bin/docker "\$@"
WRAPPER
}

test_rollback_stop() {
  echo "== a container gone since docker ps must not fail the rollback"
  new_host
  load_images
  load_set "${old_images[@]}"
  converge -e "n8n_version=$old_version"
  play "$here/verify.yml"
  install_stop_wrapper 'Error response from daemon: No such container: deadbeef'
  failed_update stop-gone -vvv
  hx rm /usr/local/sbin/docker
  converge -e "n8n_version=$old_version"
  hx test ! -e "$marker" || fail "a successful run with $old_version kept the marker"

  echo "== a stop that fails without a message must fail the rollback"
  install_stop_wrapper none
  hx docker tag "$busybox" "test.invalid/n8n:$version"
  play_fails stop-failed "$here/converge.yml" -vvv -e n8n_image=test.invalid/n8n -e n8n_health_timeout=30 \
    -e n8n_rollback_timeout=300
  # The task name is in the banner too: it must be in the failure message.
  grep -E "and rolling back to $old_version failed too.*Stop the containers of n8n that still run" "$out/stop-failed.log" >/dev/null \
    || { cat "$out/stop-failed.log" >&2; fail "stop-failed.log lacks the failed rollback with the stop task"; }
  expect_no_secrets stop-failed
  hx grep -qx "rolled_back_to: null" "$marker" || fail "the marker records a rollback: $(hx cat "$marker")"
  hx rm /usr/local/sbin/docker
}

# Fails unless the refusal <name> of an interrupted update from $old_version
# to $version names the backup <backup> and both ways out.
expect_interrupted_refusal() {
  expect_in_log "$1" "$progress exists: the n8n update from $old_version to $version did not finish"
  expect_in_log "$1" "the backup from before it is $2"
  expect_in_log "$1" "set n8n_restore_interrupted: true for one run to restore it"
  expect_in_log "$1" "or remove $progress to keep n8n as it is now"
}
# A table in n8n's database made after an interrupted update, which the
# restore of its backup must drop.
write_sentinel() { sql 'CREATE TABLE IF NOT EXISTS noix_test_sentinel AS SELECT 1 AS id' >/dev/null; }
# The restore of an interrupted update with n8n_restore_interrupted:
# $old_version healthy again with the workflow, the marker and its copy gone,
# the compose file back at $old_version, the database as it was before the
# update ($migrations_before migrations, without the table of
# write_sentinel). expect_restored <name> [converge options...].
expect_restored() {
  local name="$1"
  shift
  play "$here/converge.yml" -vvv -e n8n_restore_interrupted=true "$@" >"$out/$name.log" 2>&1 \
    || { tail -n 60 "$out/$name.log" >&2; fail "the restore $name failed"; }
  expect_no_secrets "$name"
  expect_in_log "$name" "n8n in $dir runs $old_version again"
  # The first change of an update to the running n8n.
  if grep -qF "Stop n8n and its workers for the update" "$out/$name.log"; then fail "the restore $name tried the update again"; fi
  [ "$(service n8n)" = "${old_images[0]} running healthy" ] || fail "n8n after the restore $name: $(service n8n)"
  expect_no_progress "after the restore $name"
  hx grep -qF "n8n:$old_version" "$dir/compose.yaml" || fail "the compose file does not name $old_version after the restore $name"
  [ "$(sql 'SELECT count(*) FROM migrations')" = "$migrations_before" ] || fail "the database after the restore $name is not the one of $old_version"
  [ "$(sql "SELECT to_regclass('public.noix_test_sentinel') IS NULL")" = t ] \
    || fail "the database after the restore $name still has the table made after the interrupted update"
  expect_workflow_active
  wait_healthy
  expect_answer 200 '"ok":true' /webhook/noix-test -X POST
}

# The marker of an update in progress beside update-failed of the same
# backup, as a rescue leaves them that wrote update-failed and was killed
# before it removed the marker of the update in progress: both_markers
# <failed version>.
both_markers() {
  hx sh -c "printf 'from_version: $old_version\nto_version: $version\nstep: update\nbackup: $backups/20260101T000000Z-$old_version\ntime: 2026-01-01T00:00:00Z\n' >$progress"
  hx cp -p "$dir/compose.yaml" "$progress_compose"
  hx sh -c "printf 'failed_version: $1\nrolled_back_to: $old_version\nbackup: $backups/20260101T000000Z-$old_version\ntime: 2026-01-01T00:00:00Z\n' >$marker"
}
# Fails unless the healthy update <name> removed the marker of the update in
# progress before its copy, so that a run stopped in between leaves no
# marker of an update that finished.
expect_marker_removed_first() {
  local first
  first="$(awk '/^TASK \[.*: Remove the marker of the update in progress\]/ { on = 1; next } /^TASK \[/ { on = 0 } on && /item=/' "$out/$1.log" | head -n 1)"
  [[ "$first" == *"(item=$progress)"* ]] || fail "the update $1 did not remove $progress first: ${first:-no removal}"
}

# Fails unless the restored directory <dir> has the owner and mode of the
# backup's <backup dir>: expect_same_owner <dir> <backup dir>.
expect_same_owner() {
  [ "$(hx stat -c '%u:%g %a' "$1")" = "$(hx stat -c '%u:%g %a' "$2")" ] \
    || fail "$1 is $(hx stat -c '%u:%g %a' "$1"), not $(hx stat -c '%u:%g %a' "$2") as $2"
}
# Fails unless every entry of the list <entries> (one per line) is in the
# directory <dir>: expect_entries_in <dir> <entries>.
expect_entries_in() {
  local entry
  [ -n "$2" ] || fail "no entries to look for in $1"
  while IFS= read -r entry; do
    hx test -e "$1/$entry" || fail "$1 lacks $entry: $(hx ls -A "$1")"
  done <<<"$2"
}
# Makes an entry of the failed attempt that cannot be renamed in the
# directory <dir>: a mountpoint (EBUSY), as a full disk or an immutable file
# would stop a move. Sets busy (its path) and busy_before (the other
# entries, which sort before it and so are set aside first): busy_entry <dir>.
busy_entry() {
  busy="$1/zz-noix-busy"
  hx sh -c "mkdir $busy && echo failed-attempt >$busy/file && mount --bind $busy $busy"
  busy_before="$(hx sh -c "cd $1 && for e in *; do [ \"\$e\" = zz-noix-busy ] || echo \"\$e\"; done")"
}

test_interrupted() {
  echo "== n8n_restore_interrupted without an interrupted update must be refused"
  new_host
  load_images
  load_set "${old_images[@]}"
  converge -e "n8n_version=$old_version"
  note_owner_hash
  play "$here/verify.yml"
  migrations_before="$(sql 'SELECT count(*) FROM migrations')"
  note_untouched
  play_fails restore-no-marker "$here/converge.yml" -e n8n_restore_interrupted=true
  expect_in_log restore-no-marker "n8n_restore_interrupted is set, but there is no interrupted update in $dir; remove the variable"
  expect_untouched restore-no-marker

  echo "== a marker of an update in progress that the role did not write must be refused"
  hx sh -c "echo 'not: [yaml' >$progress"
  play_fails bad-marker "$here/converge.yml"
  expect_in_log bad-marker "$progress exists, but it is not YAML or lacks step or to_version"
  expect_untouched bad-marker
  hx sh -c "printf 'from_version: $old_version\n' >$progress"
  play_fails bad-marker-keys "$here/converge.yml"
  expect_in_log bad-marker-keys "$progress exists, but it is not YAML or lacks step or to_version"
  expect_untouched bad-marker-keys
  hx sh -c "printf 'from_version: $old_version\nto_version: $version\nstep: update\ntime: 2026-01-01T00:00:00Z\n' >$progress"
  play_fails bad-marker-backup "$here/converge.yml"
  expect_in_log bad-marker-backup "$progress exists, but it is not YAML or lacks step or to_version"
  expect_untouched bad-marker-backup
  hx rm "$progress"
  # One that cannot be read: refused as well, and its copy stays.
  hx mkdir "$progress"
  hx sh -c "umask 077; echo stale >$progress_compose"
  play_fails unreadable-marker "$here/converge.yml"
  expect_in_log unreadable-marker "$progress exists, but it is not YAML or lacks step or to_version"
  expect_untouched unreadable-marker
  hx test -e "$progress_compose" || fail "the refused run unreadable-marker removed $progress_compose"
  hx rm -r "$progress" "$progress_compose"

  echo "== beside update-failed, the marker of an update in progress must be removed and update-failed decide"
  both_markers "$version"
  # With n8n_restore_interrupted, update-failed refuses first and says that
  # the variable does not apply.
  play_fails both-markers-restore "$here/converge.yml" -e n8n_restore_interrupted=true
  expect_in_log both-markers-restore "$marker exists: the n8n update to $version failed"
  expect_in_log both-markers-restore "n8n_restore_interrupted does not apply while $marker exists: no interrupted update is left to restore"
  expect_no_progress "beside update-failed"
  both_markers "$version"
  play_fails both-markers "$here/converge.yml"
  expect_in_log both-markers "$marker exists: the n8n update to $version failed"
  expect_in_log both-markers "rolled back to $old_version"
  if grep -qF "n8n_restore_interrupted does not apply" "$out/both-markers.log"; then
    fail "the refusal both-markers names n8n_restore_interrupted, which is not set"
  fi
  expect_no_progress "beside update-failed"
  hx test -e "$marker" || fail "the run removed $marker"
  [ "$(hx sha256sum "$dir/compose.yaml")" = "$compose_before" ] || fail "the refused run both-markers changed the compose file"
  [ "$(containers)" = "$containers_before" ] || fail "the refused run both-markers created or removed containers"
  # A run that another refusal stops (here: another PostgreSQL major) keeps
  # both markers; one that gets past every refusal removes the marker of the
  # update in progress, and, as it succeeds, update-failed of another version.
  both_markers 99.0.0
  markers_before="$(hx sha256sum "$marker" "$progress" "$progress_compose")"
  play_fails both-markers-refused "$here/converge.yml" -e "n8n_version=$old_version" \
    -e n8n_postgres_image=docker.io/library/postgres:19
  expect_in_log both-markers-refused "docker.io/library/postgres:19 is PostgreSQL 19, but the database"
  expect_untouched both-markers-refused
  [ "$(hx sha256sum "$marker" "$progress" "$progress_compose")" = "$markers_before" ] \
    || fail "the refused run both-markers-refused changed $marker, $progress or $progress_compose"
  converge -v -e "n8n_version=$old_version"
  expect_no_progress "after a run beside update-failed of the same backup"
  hx test ! -e "$marker" || fail "the successful run kept $marker of another version"
  expect_idempotent -e "n8n_version=$old_version"

  echo "== an update killed once its compose file names $version must be refused until it is restored"
  play_killed interrupted "grep -qF 'n8n:$version' $dir/compose.yaml" -vvv
  expect_no_secrets interrupted
  hx grep -qx "step: update" "$progress" || fail "the marker does not record the step update: $(hx cat "$progress")"
  hx grep -qx "from_version: $old_version" "$progress" || fail "the marker does not name $old_version: $(hx cat "$progress")"
  hx grep -qx "to_version: $version" "$progress" || fail "the marker does not name $version: $(hx cat "$progress")"
  backup="$(hx sed -n 's/^backup: //p' "$progress")"
  [ "$(hx head -c 5 "$backup/n8n.dump")" = PGDMP ] || fail "the marker's backup $backup has no dump"
  for file in "$progress" "$progress_compose"; do
    [ "$(hx stat -c '%a %U' "$file" 2>&1)" = "600 root" ] || fail "$file is not root's with mode 0600: $(hx stat -c '%a %U' "$file" 2>&1)"
  done
  hx cmp -s "$progress_compose" "$backup/compose.yaml" || fail "$progress_compose is not the compose file from before the update"
  write_sentinel
  note_untouched
  play_fails interrupted-refused "$here/converge.yml" -vvv
  expect_interrupted_refusal interrupted-refused "$backup"
  expect_no_secrets interrupted-refused
  expect_untouched interrupted-refused

  echo "== beside update-failed of another update, the marker of an update in progress must still be refused"
  # As an earlier update to another version leaves it that was rolled back:
  # it stays through updates to other versions.
  hx sh -c "printf 'failed_version: 99.0.0\nrolled_back_to: $old_version\nbackup: $backups/20200101T000000Z-$old_version\ntime: 2020-01-01T00:00:00Z\n' >$marker"
  markers_before="$(hx sha256sum "$marker" "$progress" "$progress_compose")"
  play_fails other-update-failed "$here/converge.yml" -vvv
  expect_interrupted_refusal other-update-failed "$backup"
  expect_no_secrets other-update-failed
  expect_untouched other-update-failed
  [ "$(hx sha256sum "$marker" "$progress" "$progress_compose")" = "$markers_before" ] \
    || fail "the refused run other-update-failed changed $marker, $progress or its copy"
  # One of another backup that refuses this version: with
  # n8n_restore_interrupted, it comes first and says to deal with it,
  # then restore the interrupted update with the variable.
  hx sh -c "printf 'failed_version: $version\nrolled_back_to: $old_version\nbackup: $backups/20200101T000000Z-$old_version\ntime: 2020-01-01T00:00:00Z\n' >$marker"
  markers_before="$(hx sha256sum "$marker" "$progress" "$progress_compose")"
  play_fails other-update-failed-restore "$here/converge.yml" -e n8n_restore_interrupted=true
  expect_in_log other-update-failed-restore "n8n_restore_interrupted does not apply while $marker exists: deal with it first as said, then run the role again with the variable"
  expect_untouched other-update-failed-restore
  [ "$(hx sha256sum "$marker" "$progress" "$progress_compose")" = "$markers_before" ] \
    || fail "the refused run other-update-failed-restore changed $marker, $progress or $progress_compose"
  hx sh -c "printf 'failed_version: 99.0.0\nrolled_back_to: $old_version\nbackup: $backups/20200101T000000Z-$old_version\ntime: 2020-01-01T00:00:00Z\n' >$marker"
  # A copy of the compose file that cannot be read (here: a directory) fails
  # the restore with a message of its own, before any change.
  hx mkdir "$dir/copy-dir"
  play_fails unreadable-copy "$here/converge.yml" -vvv -e n8n_restore_interrupted=true \
    -e "n8n_update_marker_compose=$dir/copy-dir"
  expect_in_log unreadable-copy "Reading $dir/copy-dir, the copy of the compose file from before the interrupted update, failed"
  expect_no_secrets unreadable-copy
  expect_untouched unreadable-copy
  hx rmdir "$dir/copy-dir"
  # As a restore leaves it that was stopped while it put the home back: n8n
  # stopped, the copy of the backup's home made, the home found set aside,
  # none put back yet. The next restore puts it back all the same.
  hx sh -c "cd $dir && docker compose stop" >/dev/null 2>&1
  set_aside="$(hx ls -A "$dir/data/home")"
  hx sh -c "cp -a $backup/home $dir/data/.home.restore && mkdir -m 0700 $backup-failed $backup-failed/home \
    && find $dir/data/home -mindepth 1 -maxdepth 1 -exec mv {} $backup-failed/home/ \;"
  # Beside update-failed of another version, which the healthy restore
  # removes as any run that succeeds.
  expect_restored interrupted-restore
  hx test ! -e "$marker" || fail "the restore kept $marker of another version"
  hx test ! -e "$dir/data/.home.restore" || fail "the restore left $dir/data/.home.restore"
  expect_same_owner "$dir/data/home" "$backup/home"
  # What the stopped restore set aside stays there.
  expect_entries_in "$backup-failed/home" "$set_aside"

  echo "== an update killed during its rollback must be refused until it is restored"
  hx docker tag "$busybox" "test.invalid/n8n:$version"
  play_killed interrupted-rollback \
    "backup=\$(sed -n 's/^backup: //p' $progress) && [ -n \"\$backup\" ] && [ -e \"\$backup-failed\" ]" \
    -vvv -e n8n_image=test.invalid/n8n -e n8n_health_timeout=30 -e n8n_rollback_timeout=300
  expect_no_secrets interrupted-rollback
  # The killed run was the first one without the variable after the
  # restore, so it tried the update to $version again (into the failed
  # start and its rollback).
  grep -qF "Stop n8n and its workers for the update" "$out/interrupted-rollback.log" \
    || fail "the run after the restore of $old_version did not update to $version"
  hx test ! -e "$marker" || fail "the killed rollback wrote $marker: $(hx cat "$marker")"
  hx grep -qx "step: update" "$progress" || fail "the marker does not record the step update: $(hx cat "$progress")"
  backup="$(hx sed -n 's/^backup: //p' "$progress")"
  write_sentinel
  note_untouched
  play_fails rollback-refused "$here/converge.yml" -vvv
  expect_interrupted_refusal rollback-refused "$backup"
  expect_no_secrets rollback-refused
  expect_untouched rollback-refused
  expect_restored rollback-restore
  hx test -d "$backup-failed" || fail "the home of the failed attempt in $backup-failed is gone"
  # The rollback that was stopped had set it aside already, so the home found
  # by the restore went to a directory of its own.
  [ -n "$(hx sh -c "ls -d $backup-failed-*")" ] || fail "the restore after the stopped rollback kept no $backup-failed-<time>"
  hx docker rmi "test.invalid/n8n:$version" >/dev/null

  echo "== an update whose copy cannot be written must fail before the backup with a message of its own"
  play_fails copy-fails "$here/converge.yml" -vvv -e n8n_update_marker_compose=/nonexistent/compose.yaml
  expect_in_log copy-fails "failed before anything changed"
  expect_in_log copy-fails "Writing /nonexistent/compose.yaml, the copy of the compose file from before the update, failed"
  expect_no_secrets copy-fails
  expect_no_progress "after the update whose copy failed"
  [ "$(service n8n)" = "${old_images[0]} running healthy" ] || fail "n8n after the update whose copy failed: $(service n8n)"

  echo "== in queue mode, the restore of an interrupted update that adds a worker must stop every worker first"
  load_set "$runners_image:$old_version" "$runners_image:$version"
  queue=(-e n8n_workers=1 "${runners_on[@]}")
  converge -e "n8n_version=$old_version" "${queue[@]}"
  play "$here/verify.yml" "${queue[@]}"
  expect_ran_on_worker worker-1
  migrations_before="$(sql 'SELECT count(*) FROM migrations')"
  # Killed once worker-2, which only the new compose file names, runs.
  play_killed interrupted-queue \
    "docker ps -q --filter label=com.docker.compose.project=n8n --filter label=com.docker.compose.service=worker-2 | grep -q ." \
    -vvv "${runners_on[@]}" -e n8n_workers=2
  expect_no_secrets interrupted-queue
  backup="$(hx sed -n 's/^backup: //p' "$progress")"
  [ -n "$backup" ] || fail "the killed update left no marker with a backup: $(hx cat "$progress" 2>&1)"
  write_sentinel
  note_untouched
  play_fails queue-refused "$here/converge.yml" -vvv "${runners_on[@]}" -e n8n_workers=2
  expect_interrupted_refusal queue-refused "$backup"
  expect_no_secrets queue-refused
  expect_untouched queue-refused
  # And a container of a service that no compose file names, as a worker of
  # yet another n8n_workers would be.
  hx docker run -d --label com.docker.compose.project=n8n --label com.docker.compose.service=worker-3 \
    --label com.docker.compose.oneoff=False "$busybox" sleep 86400 >/dev/null
  # The containers' events during the restore: no worker may stop after the
  # database is started again for the restore, so none ran while it was
  # restored.
  docker exec "$host" docker events --filter type=container --filter label=com.docker.compose.project=n8n \
    --format '{{.Action}} {{index .Actor.Attributes "com.docker.compose.service"}}' >"$out/queue-restore-events.log" &
  events_pid=$!
  expect_restored queue-restore "${queue[@]}"
  kill "$events_pid" 2>/dev/null || true
  wait "$events_pid" 2>/dev/null || true
  grep -qx 'start db' "$out/queue-restore-events.log" \
    || fail "the restore did not start the database again: $(tr '\n' ';' <"$out/queue-restore-events.log")"
  # worker-2 and worker-3 ran when the restore began: each must stop before
  # the database is started for the restore, and no worker after it.
  if ! awk '$0 == "start db" && !db { db = NR }
            /^die worker-/ { if (db) late = 1; else died[$2] = 1 }
            END { exit !(!late && died["worker-2"] && died["worker-3"]) }' "$out/queue-restore-events.log"; then
    fail "a worker ran while the database was restored: $(tr '\n' ';' <"$out/queue-restore-events.log")"
  fi
  [ "$(service worker-1)" = "${old_images[0]} running healthy" ] || fail "worker-1 after the restore: $(service worker-1)"
  for service in runners runners-worker-1; do
    [ "$(service "$service")" = "$runners_image:$old_version running healthy" ] || fail "$service after the restore: $(service "$service")"
  done
  expect_services db n8n redis worker-1 runners runners-worker-1
  [ -z "$(hx docker ps -aq --filter label=com.docker.compose.project=n8n --filter label=com.docker.compose.service=worker-2)" ] \
    || fail "a worker-2 container is left after the restore"
  # compose leaves the container it did not create; it must not run.
  [ -z "$(hx docker ps -q --filter label=com.docker.compose.project=n8n --filter label=com.docker.compose.service=worker-3)" ] \
    || fail "the worker-3 container runs after the restore"
  hx sh -c "docker rm -f \$(docker ps -aq --filter label=com.docker.compose.service=worker-3)" >/dev/null
  expect_ran_on_worker worker-1

  echo "== an update killed during its backup must be cleaned up and done by the next run"
  play_killed interrupted-backup "ls -d $backups/*.partial" -v "${queue[@]}"
  expect_no_secrets interrupted-backup
  hx grep -qx "step: backup" "$progress" || fail "the marker does not record the step backup: $(hx cat "$progress")"
  # The variable is refused for it, naming why, and nothing is cleaned up.
  play_fails backup-restore "$here/converge.yml" -e n8n_restore_interrupted=true "${queue[@]}"
  expect_in_log backup-restore "n8n_restore_interrupted is set, but there is no interrupted update in $dir; remove the variable"
  expect_in_log backup-restore "records an update that stopped during its backup"
  hx test -e "$progress" || fail "the refused run removed the marker of the update stopped during its backup"
  converge -v "${queue[@]}"
  expect_no_secrets converge
  grep -q "update.yml" "$out/converge.log" || fail "the run after the interrupted backup was not an update"
  expect_marker_removed_first converge
  [ "$(service n8n)" = "${images[0]} running healthy" ] || fail "n8n after the update: $(service n8n)"
  [ "$(service worker-1)" = "${images[0]} running healthy" ] || fail "worker-1 after the update: $(service worker-1)"
  if hx sh -c "ls -d $backups/*.partial" >/dev/null 2>&1; then
    fail "the update left a partial backup: $(hx ls "$backups")"
  fi
  expect_no_progress "after the update"
  wait_healthy
  expect_workflow_active
  expect_ran_on_worker worker-1
  expect_idempotent "${queue[@]}"

  echo "== the copy of the compose file left without its marker must be removed"
  hx sh -c "umask 077; echo stale >$progress_compose"
  converge -v "${queue[@]}"
  expect_no_secrets converge
  expect_no_progress "after a run that found a copy without a marker"

  echo "== a restore of an interrupted update that fails must record a failed rollback"
  # The installed release under a name that is then untagged: the restore
  # cannot start it again (no such registry), after the database was
  # recreated and loaded. The newer release is busybox under that name.
  new_pin=2.99.0
  hx docker tag "${images[0]}" "test.invalid/n8n:$version"
  hx docker tag "$busybox" "test.invalid/n8n:$new_pin"
  # No such release of the runners either; the pull before the update needs
  # the image to exist.
  hx docker tag "$busybox" "$runners_image:$new_pin"
  converge -e "n8n_version=$version" -e n8n_image=test.invalid/n8n "${queue[@]}"
  play_killed interrupted-failing "grep -qF 'test.invalid/n8n:$new_pin' $dir/compose.yaml" -v \
    -e "n8n_version=$new_pin" -e n8n_image=test.invalid/n8n "${queue[@]}"
  expect_no_secrets interrupted-failing
  backup="$(hx sed -n 's/^backup: //p' "$progress")"
  [ -n "$backup" ] || fail "the killed update left no marker with a backup: $(hx cat "$progress" 2>&1)"
  hx docker rmi "test.invalid/n8n:$version" >/dev/null
  play_fails restore-failed "$here/converge.yml" -vvv -e "n8n_version=$new_pin" -e n8n_image=test.invalid/n8n \
    -e n8n_restore_interrupted=true -e n8n_health_timeout=60 "${queue[@]}"
  expect_in_log restore-failed "Restoring n8n $version in $dir from the backup $backup after the interrupted update to $new_pin failed"
  expect_in_log restore-failed "Roll back by hand in $dir"
  expect_no_secrets restore-failed
  hx grep -qx "failed_version: $new_pin" "$marker" || fail "the marker does not name $new_pin: $(hx cat "$marker" 2>&1)"
  hx grep -qx "rolled_back_to: null" "$marker" || fail "the marker does not record a failed rollback: $(hx cat "$marker")"
  hx grep -qx "backup: $backup" "$marker" || fail "the marker does not name the backup $backup: $(hx cat "$marker")"
  hx grep -q "^restore_error: ." "$marker" || fail "the marker records no restore error: $(hx cat "$marker")"
  expect_no_progress "after the failed restore"
  note_untouched
  play_fails restore-failed-blocked "$here/converge.yml" -e "n8n_version=$new_pin" -e n8n_image=test.invalid/n8n "${queue[@]}"
  expect_in_log restore-failed-blocked "$marker exists: the n8n update to $new_pin failed"
  expect_in_log restore-failed-blocked "The role refuses every version"
  expect_untouched restore-failed-blocked

  echo "== a restore that cannot set an entry of the home aside must fail and keep what the failed attempt left"
  # An interrupted update to $version from a backup of $old_version, beside
  # no update-failed.
  hx rm "$marker"
  backup="$(hx sh -c "ls -d $backups/*-$old_version | tail -n 1")"
  hx sh -c "printf 'from_version: $old_version\nto_version: $version\nstep: update\nbackup: $backup\ntime: 2026-01-01T00:00:00Z\n' >$progress \
    && cp -p $backup/compose.yaml $progress_compose"
  busy_entry "$dir/data/home"
  play_fails restore-busy "$here/converge.yml" -e "n8n_version=$new_pin" -e n8n_image=test.invalid/n8n \
    -e n8n_restore_interrupted=true -e n8n_rollback_timeout=60 "${queue[@]}"
  expect_in_log restore-busy "Restoring n8n $old_version in $dir from the backup $backup after the interrupted update to $version failed (Put the n8n home back:"
  [ "$(hx cat "$busy/file")" = failed-attempt ] || fail "the entry that could not be set aside lost its content"
  expect_entries_in "$backup-failed/home" "$busy_before"
  hx test -d "$dir/data/.home.restore" || fail "the copy was put in place although an entry was not set aside"
}

test_missing_data() {
  echo "== a missing data volume must be refused in every state and nothing created"
  new_host
  load_images
  load_set "${old_images[@]}"
  converge -e "n8n_version=$old_version"
  hx sh -c "cd $dir && docker compose stop" >/dev/null 2>&1
  # As an unmounted volume leaves it: its mountpoint, empty.
  hx mv "$dir/data" "$dir/data.away"
  hx mkdir "$dir/data"
  if hx sh -c "cd $dir && docker compose start" >"$out/start-missing.log" 2>&1; then
    fail "docker compose start succeeded without the data directories"
  fi
  [ -z "$(hx sh -c "cd $dir && docker compose ps --quiet")" ] || fail "a container runs without the data directories"
  note_untouched
  # missing_refused <name> [extra vars...]
  missing_refused() {
    local name="$1"
    shift
    play_fails "$name" "$here/converge.yml" "$@"
    expect_in_log "$name" "$dir/data lacks postgres, home, files"
    expect_in_log "$name" "is the volume mounted?"
    expect_untouched "$name"
    [ -z "$(hx ls -A "$dir/data")" ] || fail "the refused run $name created in $dir/data: $(hx ls -A "$dir/data")"
    [ -z "$(hx sh -c "cd $dir && docker compose ps --quiet")" ] || fail "the refused run $name started a container"
  }
  # A run without changes, a reconfigure (another environment variable), an
  # update (the newer version) and a run after a failed update (its marker,
  # which the data check comes before).
  missing_refused missing-data -e "n8n_version=$old_version"
  missing_refused missing-data-reconfigure -e "n8n_version=$old_version" -e '{"n8n_env": {"TEST_SETTING": "1"}}'
  missing_refused missing-data-update
  printf 'failed_version: %s\nrolled_back_to: null\nbackup: /nonexistent\n' "$version" | hx sh -c "cat >$marker"
  missing_refused missing-data-marker
  hx rm "$marker"

  echo "== with the data back the installation must run as before"
  hx rmdir "$dir/data"
  hx mv "$dir/data.away" "$dir/data"
  hx sh -c "cd $dir && docker compose start" >/dev/null 2>&1
  wait_healthy
  expect_idempotent -e "n8n_version=$old_version"
}

test_mountpoint() {
  echo "== n8n_data_dir_mountpoint must refuse a data directory that is not a mountpoint"
  new_host
  mountpoint_vars=(-e '{"n8n_data_dir_mountpoint": true}')
  role_fails not-mountpoint "${mountpoint_vars[@]}"
  expect_in_log not-mountpoint "$dir/data is not a mountpoint"
  expect_in_log not-mountpoint "is the volume mounted?"
  hx test ! -e "$dir" || fail "the refused run created $dir"
  hx mkdir -p "$dir/data"
  role_fails not-mountpoint-dir "${mountpoint_vars[@]}"
  expect_in_log not-mountpoint-dir "$dir/data is not a mountpoint"
  [ -z "$(hx ls -A "$dir/data")" ] || fail "the refused run created in $dir/data: $(hx ls -A "$dir/data")"
  [ "$(hx ls -A "$dir")" = data ] || fail "the refused run created in $dir: $(hx ls -A "$dir")"

  echo "== install onto a mountpoint"
  hx mount -t tmpfs tmpfs "$dir/data"
  load_images
  converge "${mountpoint_vars[@]}"
  hx mountpoint -q "$dir/data" || fail "$dir/data is no longer a mountpoint"
  hx sh -c "find $dir/data/postgres -name PG_VERSION | grep -q ." || fail "the database is not on the mountpoint"
  hx test -d "$dir/data/home" || fail "the n8n home is not on the mountpoint"
  expect_idempotent "${mountpoint_vars[@]}"
}

# All scenarios by default; NOIXDEV_INFRA_N8N_TESTS="refusals router" runs
# only these (router installs a host when install did not run before).
for scenario in ${NOIXDEV_INFRA_N8N_TESTS:-refusals install router queue runners update queue_update failed_update rollback_stop interrupted missing_data mountpoint}; do
  case "$scenario" in
    refusals | install | router | queue | runners | update | queue_update | failed_update | rollback_stop | interrupted | missing_data | mountpoint) "test_$scenario" ;;
    *) fail "unknown scenario $scenario (refusals, install, router, queue, runners, update, queue_update, failed_update, rollback_stop, interrupted, missing_data, mountpoint)" ;;
  esac
done

noix_done
echo "== all n8n tests passed"
