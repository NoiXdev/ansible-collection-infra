#!/usr/bin/env bash
# End-to-end test of the hortix role on a throwaway systemd host per Ubuntu
# release, with Docker inside (the docker role) and the traefik role in front
# (plain HTTP on 127.0.0.1: the entrypoint web on port 80 and internal on
# 8081; vars.yml). hortix.test resolves to 127.0.0.1 on the test host.
#   refusals  settings the role must refuse: each run fails with its message
#             and leaves no /opt/hortix
#   allinone  all-in-one with RustFS (s3.test) as target: the files and their
#             modes, the web interface on 127.0.0.1:8080 and through Traefik
#             on the internal entrypoint only, a labelled container backed up
#             by a policy every minute; without a configuration Hortix logs a
#             setup token and the role says where
#   hub       hub mode: the gateway on 127.0.0.1:8443, no Docker socket, no
#             stop grace period, the web interface through Traefik
#   apply     a policy change reloaded (same container, backups go on), an
#             agent setting and a changed secret file recreate Hortix, a
#             secret still referenced but removed refused by hortix config
#             validate with everything left as it was, a changed secret key
#             refused; without the recorded fingerprint the right key adopted
#             and a wrong one refused
#   update    1.0.0-rc.0 (the default re-tagged) updated to the default with
#             the hub's data kept; a lower version refused
#   agent     an all-in-one hub with its gateway on the test host's address
#             and agents on a second test host (agent.yml): check mode makes
#             no token and writes nothing; hortix_enroll_hub enrolls with a
#             token made on the hub, the rerun and a rerun after a Docker
#             restart change nothing, a labelled container gets an archive;
#             hortix_enroll_token enrolls; an expired token fails with the
#             hub's address and the agent's last log line, a fresh one
#             enrolls; no token in any output
#   standalone  a standalone agent with a key from hortix keygen: no ports, the
#             Docker socket, an archive the identity opens (hortix archive
#             inspect); a changed target reloaded, agent.discovery_interval
#             recreates it
#   check_mode  --check on a fresh host and on an installed one with a
#             changed policy: no error, nothing written, no container touched
# Each scenario but refusals removes its installation at the end.
# Every converge runs at -v, and its output must not hold a test secret.
#
# HORTIX_UBUNTU selects the releases (default "24.04 26.04");
# NOIXDEV_INFRA_HORTIX_TESTS selects scenarios (see the end of the file);
# KEEP=1 leaves the test hosts running.
# The single-quoted scripts expand inside the test host, not here.
# shellcheck disable=SC2016
set -euo pipefail

here="$(cd "$(dirname "$0")" && pwd)"
tests="$(dirname "$here")"
root="$(dirname "$tests")"
# Each release writes to tests/output/hortix-<release> (set in the loop at
# the end), so tests/all.sh can run the entries hortix-24.04 and hortix-26.04
# at the same time.
out="$tests/output/hortix"
releases="${HORTIX_UBUNTU:-24.04 26.04}"
host=

app_dir=/opt/hortix
# The image tag of the role's default, also the demo container's image.
version=1.0.0-rc.1

# Generated for this run, so that no test secret lives in the repository.
secret_key="$(openssl rand -hex 32)"
s3_secret="$(openssl rand -hex 20)"
admin_password="$(openssl rand -hex 16)"
# No converge's output may hold one of these.
secrets=("$secret_key" "$s3_secret" "$admin_password")

cleanup() {
  [ "${KEEP:-0}" = 1 ] || [ -z "$host" ] || docker rm -f -v "$host" >/dev/null 2>&1 || true
  [ "${KEEP:-0}" = 1 ] || [ -z "${agent:-}" ] || docker rm -f -v "$agent" >/dev/null 2>&1 || true
}
# shellcheck source=/dev/null
. "$here/../lib/suite.sh"
noix_exit_guard

mkdir -p "$out" "$tests/output/ansible_collections/noixdev"
noix_link_collection "$root" "$tests/output"
export ANSIBLE_COLLECTIONS_PATH="$tests/output:${ANSIBLE_COLLECTIONS_PATH:-$HOME/.ansible/collections}"

fail() { echo "$*" >&2; exit 1; }

# h <cmd...>: run in the test host; hi: the same with this script's stdin.
h() { docker exec "$host" "$@"; }
hi() { docker exec -i "$host" "$@"; }

# Fails when the file holds a test secret: expect_no_secrets <file> <what>.
expect_no_secrets() {
  local secret
  for secret in "${secrets[@]}"; do
    if grep -qF -- "$secret" "$1"; then
      fail "$2 holds a test secret (${secret:0:4}...): $(grep -nF -- "$secret" "$1" | head -n 3 | cut -c1-200)"
    fi
  done
}

# play [-e ...]: the test host's playbook at -v; its output goes to
# converge.log, which must hold no test secret, whether the run failed or not.
play() {
  local rc=0
  local noix_cache_play=() && noix_cache_array noix_cache_play noix_cache_play_args
  ansible-playbook -v -i "$here/inventory.yml" -e "test_host=$host" ${noix_cache_play[@]+"${noix_cache_play[@]}"} "$here/converge.yml" "$@" >"$out/converge.log" 2>&1 || rc=$?
  expect_no_secrets "$out/converge.log" "the converge output"
  return "$rc"
}
# converge [-e ...]: play, which must succeed.
converge() {
  play "$@" || { cat "$out/converge.log" >&2; fail "converge failed"; }
}
# converge_fails [-e ...]: play, which must fail.
converge_fails() {
  if play "$@"; then cat "$out/converge.log" >&2; fail "converge succeeded, but must fail"; fi
}
# converge_unchanged [-e ...]: the same again, which must change nothing.
converge_unchanged() {
  converge "$@"
  grep -Eq 'changed=0 +unreachable=0 +failed=0' "$out/converge.log" \
    || { cat "$out/converge.log" >&2; fail "the repeated converge changed something"; }
}
expect_in_log() {
  grep -qF -- "$1" "$out/converge.log" || { cat "$out/converge.log" >&2; fail "the converge output lacks: $1"; }
}

# The secrets every role run needs, in a file of mode 0600: the secret key,
# the S3 secret and the admin password as Hortix secrets, the S3 access key
# (not a secret, but passed the same way) in the environment.
write_role_vars() {
  (
    umask 077
    env "KEY=$secret_key" "S3=$s3_secret" "ADMIN=$admin_password" python3 -c '
import json, os
print(json.dumps({"test_hortix": True, "hortix_secret_key": os.environ["KEY"],
                  "hortix_secrets": {"s3_secret": os.environ["S3"],
                                     "admin_password": os.environ["ADMIN"]},
                  "hortix_env": {"S3_ACCESS_KEY": "hortixtest"}}))' >"$out/role-vars.json"
  )
}
# role_converge [-e ...]: the host's playbook with the role; the variants as above.
role_converge() { converge -e "@$out/role-vars.json" "$@"; }
role_converge_unchanged() { converge_unchanged -e "@$out/role-vars.json" "$@"; }
role_converge_fails() { converge_fails -e "@$out/role-vars.json" "$@"; }

# start_host <ubuntu>: a fresh systemd host with Docker and Traefik.
start_host() {
  local ubuntu="$1"
  host="noixdev-hortix-$ubuntu"
  docker build -q --build-arg "UBUNTU=$ubuntu" -t "noixdev-infra-host:$ubuntu" "$tests/host" >/dev/null
  docker rm -f -v "$host" >/dev/null 2>&1 || true
  # The anonymous volumes give the inner Docker a file system it can mount
  # overlays on; "docker rm -v" removes them with the host.
  noix_cache_run=() && noix_cache_array noix_cache_run noix_cache_run_args
  docker run -d --privileged --cgroupns=host -v /sys/fs/cgroup:/sys/fs/cgroup:rw \
    --tmpfs /run --tmpfs /run/lock -v /var/lib/docker -v /var/lib/containerd \
    --name "$host" ${noix_cache_run[@]+"${noix_cache_run[@]}"} "noixdev-infra-host:$ubuntu" >/dev/null
  noix_cache_host_setup "$host"
  until (h systemctl is-system-running 2>/dev/null || true) | grep -Eq "running|degraded"; do sleep 1; done
  # The image's policy-rc.d (exit 101) keeps package scripts from starting
  # services; servers have none.
  h rm -f /usr/sbin/policy-rc.d
  h sh -c 'echo "127.0.0.1 hortix.test" >>/etc/hosts'

  echo "== test host (ubuntu $ubuntu)"
  converge
  converge_unchanged
  write_role_vars
}

# refused <message> [-e ...]: the role stops before any change, with a message.
refused() {
  local message="$1"
  shift
  role_converge_fails "$@"
  grep -qF -- "$message" "$out/converge.log" \
    || { cat "$out/converge.log" >&2; fail "the refusal lacks \"$message\""; }
  h test ! -e "$app_dir" || fail "$message: $app_dir was created"
}

test_refusals() {
  echo "== refusals (ubuntu $1)"
  local hub=(-e hortix_mode=hub -e hortix_grpc_public_addr=hub.hortix.test:8443 -e '{"hortix_grpc_bind": ["127.0.0.1"]}')
  refused "hortix_mode" -e hortix_mode=server
  refused "hortix_version" -e hortix_version=latest
  refused "hortix_version" -e hortix_version=v1.0.0
  refused "hortix_secret_key" "${hub[@]}" -e hortix_secret_key=
  refused "hortix_secret_key" -e "hortix_secret_key=${secret_key:1}"
  refused "hortix_grpc_bind" -e hortix_mode=hub -e hortix_grpc_public_addr=hub.hortix.test:8443
  refused "hortix_grpc_public_addr" -e hortix_mode=hub -e '{"hortix_grpc_bind": ["127.0.0.1"]}'
  refused "hortix_grpc_public_addr" -e '{"hortix_grpc_bind": ["127.0.0.1"]}'
  refused "hortix_traefik_entrypoint" -e hortix_traefik_entrypoint=
  refused "hortix_hub_url" -e hortix_mode=agent -e hortix_enroll_token=hxa1.test
  refused "hortix_hub_url" -e hortix_mode=standalone -e hortix_hub_url=hub.hortix.test:8443 \
    -e '{"hortix_config": {"encryption": {"recipients": ["age1test"]}}}'
  refused "encryption.recipients" -e hortix_mode=standalone
  refused "hortix_enroll_token" -e hortix_mode=agent -e hortix_hub_url=hub.hortix.test:8443
  refused "hortix_enroll_hub" -e hortix_mode=agent -e hortix_hub_url=hub.hortix.test:8443 \
    -e hortix_enroll_hub=nosuchhost
  refused "hortix_secrets" -e '{"hortix_secrets": {"Bad/Name": "bad-name-test-value"}}'
  refused "hub.data_dir" -e '{"hortix_config": {"hub": {"data_dir": "/srv/hortix"}}}'
  refused "agent.data_dir" -e '{"hortix_config": {"agent": {"data_dir": "/srv/hortix"}}}'
  refused "HORTIX_DATA_DIR" -e '{"hortix_env": {"HORTIX_DATA_DIR": "/srv/hortix"}}'
  refused "HORTIX_SECRET_KEY" -e '{"hortix_env": {"HORTIX_SECRET_KEY": "role-owned-name-test"}}'
}

# The ID of the Hortix container (stopped ones too), empty without one.
hortix_cid() {
  h docker ps --all --quiet --filter label=com.docker.compose.project=hortix \
    --filter label=com.docker.compose.service=hortix
}
# hortix_env_of: the container's environment, one variable per line.
hortix_env_of() {
  h docker inspect -f '{{range .Config.Env}}{{println .}}{{end}}' "$(hortix_cid)"
}
# status_of <url> [curl args...]: the HTTP status of a request in the test
# host, without following redirects.
status_of() {
  h curl -s -o /dev/null -w '%{http_code}' "$@" || true
}
# Removes the installation: containers, files and data.
remove_hortix() {
  if h test -e "$app_dir/compose.yaml"; then
    h docker compose --project-directory "$app_dir" down --volumes >/dev/null 2>&1 || true
  fi
  h rm -rf "$app_dir"
}

# RustFS on the Traefik network as s3.test with the bucket hortix-test, the
# backup target of the scenarios (keys: hortixtest and the run's s3_secret);
# published on port 9000 of the test host for the agent scenario's agents.
start_s3() {
  if [ -z "$(h docker ps --quiet --filter name=^rustfs$)" ]; then
    h docker run --detach --name=rustfs --network=proxy --network-alias=s3.test --publish=9000:9000 \
      --restart=unless-stopped --env=RUSTFS_ACCESS_KEY=hortixtest \
      "--env=RUSTFS_SECRET_KEY=$s3_secret" rustfs/rustfs:1.0.5 >/dev/null
  fi
  local _try
  for _try in $(seq 1 30); do
    if aws_s3 s3api head-bucket --bucket=hortix-test >/dev/null 2>&1 \
      || aws_s3 s3api create-bucket --bucket=hortix-test >/dev/null 2>&1; then
      return 0
    fi
    sleep 2
  done
  fail "RustFS does not answer"
}
# aws_s3 <args...>: the AWS CLI against RustFS on the Traefik network.
aws_s3() {
  h docker run --rm --network=proxy --env=AWS_ACCESS_KEY_ID=hortixtest \
    "--env=AWS_SECRET_ACCESS_KEY=$s3_secret" --env=AWS_DEFAULT_REGION=us-east-1 \
    amazon/aws-cli:2.31.0 --endpoint-url=http://s3.test:9000 "$@"
}
# wait_archive <job> <seconds>: an archive of the job appears in the bucket.
wait_archive() {
  local _try
  for _try in $(seq 1 "$(($2 / 5))"); do
    if aws_s3 s3 ls --recursive s3://hortix-test/ 2>/dev/null | grep -q "/$1/"; then
      return 0
    fi
    sleep 5
  done
  h docker logs --tail 30 "$(hortix_cid)" >&2 || true
  [ -z "${agent:-}" ] || a docker logs --tail 30 "$(agent_cid)" >&2 || true
  fail "no archive of the job $1 within $2 seconds"
}
# start_demo [job]: a container whose volume demo-data Hortix backs up as job demo (or [job])
# (the Hortix image, which is there anyway, sleeping).
start_demo() {
  h docker rm -f demo >/dev/null 2>&1 || true
  h docker run --detach --name=demo "--label=hortix.job=${1:-demo}" --label=hortix.volumes=demo-data \
    -v demo-data:/data --entrypoint=sleep "noixdev/hortix:$version" infinity >/dev/null
  h docker exec demo sh -c 'echo hortix-demo >/data/file'
}

# The role variables of a working all-in-one (or hub): RustFS as target, a
# policy every minute (or [schedule]), an admin from a secret file; as a JSON
# file for -e @. [endpoint] replaces s3.test:9000.
write_config_vars() {
  local schedule="${1:-* * * * *}"
  SCHEDULE="$schedule" ENDPOINT="${2:-s3.test:9000}" python3 -c '
import json, os
print(json.dumps({"hortix_bind": ["127.0.0.1"], "hortix_config": {
  "targets": [{"id": "s3", "name": "Test S3", "type": "s3", "s3": {
    "endpoint": os.environ["ENDPOINT"], "region": "us-east-1", "bucket": "hortix-test",
    "path_style": True, "insecure": True,
    "access_key": "${S3_ACCESS_KEY}", "secret_key_file": "/run/secrets/s3_secret"}}],
  "policies": [{"id": "test", "name": "Test", "default": True, "schedule": os.environ["SCHEDULE"],
                "targets": ["s3"], "retention": {"keep_last": 3}}],
  "users": [{"username": "admin", "role": "admin", "password_file": "/run/secrets/admin_password"}]}}))' >"$out/config-vars.json"
}

test_allinone() {
  echo "== allinone (ubuntu $1)"
  start_s3
  write_config_vars
  role_converge -e "@$out/config-vars.json"
  role_converge_unchanged -e "@$out/config-vars.json"
  expect_in_log "runs as all-in-one"

  # Files: no secret where it does not belong, the secret ones root 0600.
  h cat "$app_dir/config/hortix.yml" >"$out/hortix.yml"
  expect_no_secrets "$out/hortix.yml" "hortix.yml"
  h cat "$app_dir/compose.yaml" >"$out/compose.yaml"
  expect_no_secrets "$out/compose.yaml" "compose.yaml"
  local f
  for f in hortix.env secrets/s3_secret secrets/admin_password .secret_key.sha256; do
    [ "$(h stat -c '%U %a' "$app_dir/$f")" = "root 600" ] || fail "$f is not root 0600: $(h stat -c '%U %a' "$app_dir/$f")"
  done
  h test ! -e "$app_dir/.stage" || fail "the staging directory is left"
  h test ! -e "$app_dir/restart-pending" || fail "restart-pending is left"

  # Published: the web interface on 127.0.0.1 only, no gateway.
  local ports
  ports="$(h docker port "$(hortix_cid)")"
  [ "$ports" = "8080/tcp -> 127.0.0.1:8080" ] || fail "published ports: $ports"
  [ "$(status_of http://127.0.0.1:8080/)" -lt 500 ] || fail "the web interface on 127.0.0.1:8080 does not answer"

  # Through Traefik on the internal entrypoint only.
  local code
  code="$(status_of -H 'Host: hortix.test' http://127.0.0.1:8081/)"
  if [ "$code" = 404 ] || [ "$code" -ge 500 ]; then fail "hortix.test on the internal entrypoint: $code"; fi
  code="$(status_of -H 'Host: hortix.test' http://127.0.0.1:80/)"
  [ "$code" = 404 ] || fail "hortix.test on the web entrypoint: $code (must be Traefik's 404)"
  hortix_env_of | grep -qx 'HORTIX_HUB_PUBLIC_URL=https://hortix.test' || fail "HORTIX_HUB_PUBLIC_URL is not https://hortix.test"
  ! hortix_env_of | grep -q '^HORTIX_AGENT_TIMEZONE=' || fail "HORTIX_AGENT_TIMEZONE is set although hortix_timezone is empty"

  # A labelled container gets backed up by the policy every minute.
  start_demo
  wait_archive demo 240
  h docker rm -f demo >/dev/null
  remove_hortix

  # Without a configuration and users: Hortix runs and logs a setup token;
  # the report names where, not the token.
  role_converge -e '{"hortix_config": {}}'
  expect_in_log "setup_token"
  expect_in_log "docker compose logs hortix"
  # Logs are read whole before grep: under pipefail a grep -q that stops at
  # the first match leaves docker logs writing into a closed pipe (SIGPIPE,
  # 141), which made a match count as a miss on long logs.
  grep -q setup_token <<<"$(h docker logs "$(hortix_cid)" 2>&1)" || fail "no setup_token in Hortix's log"
  role_converge_unchanged -e '{"hortix_config": {}}'
  remove_hortix
}

test_hub() {
  echo "== hub (ubuntu $1)"
  local hub=(-e hortix_mode=hub -e hortix_grpc_public_addr=hub.hortix.test:8443 -e '{"hortix_grpc_bind": ["127.0.0.1"]}')
  role_converge "${hub[@]}"
  role_converge_unchanged "${hub[@]}"
  local ports
  ports="$(h docker port "$(hortix_cid)")"
  [ "$ports" = "8443/tcp -> 127.0.0.1:8443" ] || fail "published ports: $ports"
  ! h docker inspect -f '{{range .Mounts}}{{println .Source}}{{end}}' "$(hortix_cid)" | grep -q docker.sock \
    || fail "the hub has the Docker socket"
  ! grep -q stop_grace_period <(h cat "$app_dir/compose.yaml") || fail "the hub has a stop grace period"
  local code
  code="$(status_of -H 'Host: hortix.test' http://127.0.0.1:8081/)"
  if [ "$code" = 404 ] || [ "$code" -ge 500 ]; then fail "hortix.test on the internal entrypoint: $code"; fi
  remove_hortix
}

# cid_started: "<container ID> <start time>" of the Hortix container.
cid_started() {
  h docker inspect -f '{{.Id}} {{.State.StartedAt}}' "$(hortix_cid)"
}
# hx <args...>: the hortix command in the running container.
hx() { h docker exec "$(hortix_cid)" hortix "$@"; }
# write_secret_vars <file> <secret_key> <s3_secret> [admin_password]: the
# role's secrets with other values (an admin password left out when empty).
write_secret_vars() {
  (
    umask 077
    env "KEY=$2" "S3=$3" "ADMIN=${4:-}" python3 -c '
import json, os
secrets = {"s3_secret": os.environ["S3"]}
if os.environ["ADMIN"]:
    secrets["admin_password"] = os.environ["ADMIN"]
print(json.dumps({"hortix_secret_key": os.environ["KEY"], "hortix_secrets": secrets}))' >"$1"
  )
}

test_apply() {
  echo "== apply (ubuntu $1)"
  start_s3
  start_demo
  write_config_vars
  role_converge -e "@$out/config-vars.json"
  wait_archive demo 240

  # A policy change: reloaded, the container keeps running, and Hortix runs
  # on the new schedule (once a year: no new archive in the next minutes).
  local before after
  before="$(cid_started)"
  write_config_vars '0 0 1 1 *'
  role_converge -e "@$out/config-vars.json"
  [ "$(cid_started)" = "$before" ] || fail "a policy change restarted Hortix"
  grep -q 'config reloaded' <<<"$(h docker logs "$(hortix_cid)" 2>&1)" || fail "Hortix did not reload its configuration"
  h docker exec "$(hortix_cid)" cat /etc/hortix/hortix.yml | grep -qF '0 0 1 1 *' \
    || fail "Hortix does not see the new hortix.yml after the reload"
  role_converge_unchanged -e "@$out/config-vars.json"
  # A run that began before the reload may still finish.
  sleep 20
  local archives
  archives="$(aws_s3 s3 ls --recursive s3://hortix-test/ | grep -c /demo/)"
  sleep 75
  [ "$(aws_s3 s3 ls --recursive s3://hortix-test/ | grep -c /demo/)" = "$archives" ] \
    || fail "Hortix still backs up every minute after the reload"

  # A time zone Hortix does not know: refused by hortix config validate with
  # the role's environment, Hortix untouched.
  role_converge_fails -e "@$out/config-vars.json" -e hortix_timezone=Mars/Base
  expect_in_log "Hortix refuses the configuration"
  [ "$(cid_started)" = "$before" ] || fail "the refused time zone touched Hortix"

  # An image Docker cannot pull: named as such (not as a refused
  # configuration), and Hortix is not touched.
  role_converge_fails -e "@$out/config-vars.json" -e hortix_image=noixdev/hortix-does-not-exist
  expect_in_log "Docker cannot pull noixdev/hortix-does-not-exist:"
  if grep -qF "Hortix refuses the configuration" "$out/converge.log"; then
    fail "a failed pull is reported as a refused configuration"
  fi
  [ "$(cid_started)" = "$before" ] || fail "the image that cannot be pulled touched Hortix"

  # An agent setting of all-in-one: recreated, the run names the key.
  python3 - "$out/config-vars.json" <<'PY'
import json, sys
p = sys.argv[1]
d = json.load(open(p))
d["hortix_config"]["agent"] = {"discovery_interval": "30s"}
json.dump(d, open(p, "w"))
PY
  before="$(cid_started)"
  role_converge -e "@$out/config-vars.json"
  expect_in_log "agent.discovery_interval"
  after="$(cid_started)"
  [ "$after" != "$before" ] || fail "a change of agent.discovery_interval did not recreate Hortix"
  role_converge_unchanged -e "@$out/config-vars.json"

  # A changed secret file: recreated.
  local admin_new
  admin_new="$(openssl rand -hex 16)"
  secrets+=("$admin_new")
  write_secret_vars "$out/secret-vars.json" "$secret_key" "$s3_secret" "$admin_new"
  before="$(cid_started)"
  role_converge -e "@$out/config-vars.json" -e "@$out/secret-vars.json"
  [ "$(cid_started)" != "$before" ] || fail "a changed secret did not recreate Hortix"
  role_converge_unchanged -e "@$out/config-vars.json" -e "@$out/secret-vars.json"

  # A secret removed while hortix.yml still refers to it: Hortix refuses the
  # files, which stay as they were, and Hortix keeps running.
  write_secret_vars "$out/secret-vars-short.json" "$secret_key" "$s3_secret"
  before="$(cid_started)"
  role_converge_fails -e "@$out/config-vars.json" -e "@$out/secret-vars-short.json"
  expect_in_log "Hortix refuses the configuration"
  expect_in_log "admin_password"
  [ "$(cid_started)" = "$before" ] || fail "the refused configuration touched Hortix"
  h test -e "$app_dir/secrets/admin_password" || fail "the refused configuration removed a secret file"
  h test ! -e "$app_dir/.stage" || fail "the refused configuration left the staging directory"

  # A changed secret key: refused before any change.
  local other_key
  other_key="$(openssl rand -hex 32)"
  secrets+=("$other_key")
  write_secret_vars "$out/secret-vars-key.json" "$other_key" "$s3_secret" "$admin_new"
  role_converge_fails -e "@$out/config-vars.json" -e "@$out/secret-vars-key.json"
  expect_in_log "hortix_secret_key"
  [ "$(cid_started)" = "$before" ] || fail "the changed key touched Hortix"

  # Without the recorded fingerprint: the right key is adopted, a wrong one
  # refused before any change.
  h rm "$app_dir/.secret_key.sha256"
  role_converge_fails -e "@$out/config-vars.json" -e "@$out/secret-vars-key.json"
  expect_in_log "hortix_secret_key"
  h test ! -e "$app_dir/.secret_key.sha256" || fail "a wrong key was recorded"
  [ "$(cid_started)" = "$before" ] || fail "the wrong key touched Hortix"
  role_converge -e "@$out/config-vars.json" -e "@$out/secret-vars.json"
  h test -e "$app_dir/.secret_key.sha256" || fail "the right key was not recorded"
  [ "$(cid_started)" = "$before" ] || fail "adopting the key restarted Hortix"
  role_converge_unchanged -e "@$out/config-vars.json" -e "@$out/secret-vars.json"

  h docker rm -f demo >/dev/null
  remove_hortix
}

test_update() {
  echo "== update (ubuntu $1)"
  h docker pull -q "noixdev/hortix:$version" >/dev/null
  h docker tag "noixdev/hortix:$version" noixdev/hortix:1.0.0-rc.0
  role_converge -e hortix_version=1.0.0-rc.0
  grep -q 'image: noixdev/hortix:1.0.0-rc.0' <(h cat "$app_dir/compose.yaml") || fail "not installed as 1.0.0-rc.0"
  # Data in the hub's database that must survive the update.
  local token_id
  token_id="$(hx token create --ttl 1h 2>/dev/null >/dev/null; hx token list | awk 'NR == 2 {print $1}')"
  [ -n "$token_id" ] || fail "no token in the hub before the update"

  role_converge
  grep -q "image: noixdev/hortix:$version" <(h cat "$app_dir/compose.yaml") || fail "not updated to $version"
  [ "$(h docker inspect -f '{{.Config.Image}}' "$(hortix_cid)")" = "noixdev/hortix:$version" ] || fail "the container does not run $version"
  hx token list | grep -q "$token_id" || fail "the hub's data did not survive the update"
  role_converge_unchanged

  # A lower version: refused, nothing changed.
  role_converge_fails -e hortix_version=1.0.0-rc.0
  expect_in_log "1.0.0-rc.0"
  expect_in_log "$version"
  grep -q "image: noixdev/hortix:$version" <(h cat "$app_dir/compose.yaml") || fail "the downgrade changed the compose file"
  remove_hortix
}

# The agent scenario: a second test host (agent, the same image) on the test
# host's Docker network, with agent.yml.
agent=
# a <cmd...>: run in the agent host.
a() { docker exec "$agent" "$@"; }
# start_agent <ubuntu>: a fresh agent host (an earlier one removed).
start_agent() {
  agent="noixdev-hortix-agent-$1"
  docker rm -f -v "$agent" >/dev/null 2>&1 || true
  noix_cache_run=() && noix_cache_array noix_cache_run noix_cache_run_args
  docker run -d --privileged --cgroupns=host -v /sys/fs/cgroup:/sys/fs/cgroup:rw \
    --tmpfs /run --tmpfs /run/lock -v /var/lib/docker -v /var/lib/containerd \
    --name "$agent" ${noix_cache_run[@]+"${noix_cache_run[@]}"} "noixdev-infra-host:$1" >/dev/null
  noix_cache_host_setup "$agent"
  until (a systemctl is-system-running 2>/dev/null || true) | grep -Eq "running|degraded"; do sleep 1; done
  a rm -f /usr/sbin/policy-rc.d
}
# agent_play [-e ...]: agent.yml at -v with the role's secrets; its output
# goes to converge.log, which holds no secret and no token.
agent_play() {
  local rc=0
  local noix_cache_play=() && noix_cache_array noix_cache_play noix_cache_play_args
  ansible-playbook -v -i "$here/inventory.yml" -e "test_host=$host" -e "agent_host=$agent" \
    ${noix_cache_play[@]+"${noix_cache_play[@]}"} -e "@$out/role-vars.json" -e "@$out/agent-vars.json" \
    "$here/agent.yml" "$@" >"$out/converge.log" 2>&1 || rc=$?
  expect_no_secrets "$out/converge.log" "the agent's converge output"
  ! grep -q 'hxa1\.' "$out/converge.log" || fail "a token in the agent's converge output"
  return "$rc"
}
agent_converge() {
  agent_play "$@" || { cat "$out/converge.log" >&2; fail "the agent's converge failed"; }
}
agent_converge_unchanged() {
  agent_converge "$@"
  grep -Eq 'changed=0 +unreachable=0 +failed=0' "$out/converge.log" \
    || { cat "$out/converge.log" >&2; fail "the repeated agent converge changed something"; }
}
agent_converge_fails() {
  if agent_play "$@"; then cat "$out/converge.log" >&2; fail "the agent's converge succeeded, but must fail"; fi
}
# The agent's Hortix container.
agent_cid() {
  a docker ps --all --quiet --filter label=com.docker.compose.project=hortix \
    --filter label=com.docker.compose.service=hortix
}
# used_tokens: how many of the hub's tokens are used up.
used_tokens() { hx token list | grep -c 'used up' || true; }
# expect_enrolled: the agent enrolled and runs without its token.
expect_enrolled() {
  a test -e "$app_dir/compose.yaml" || fail "no compose file on the agent"
  a test ! -e "$app_dir/enroll.env" || fail "enroll.env is left on the agent"
  ! grep -q enroll.env <(a cat "$app_dir/compose.yaml") || fail "the agent's compose file still names enroll.env"
  ! a docker inspect -f '{{range .Config.Env}}{{println .}}{{end}}' "$(agent_cid)" | grep -q '^HORTIX_ENROLL_TOKEN=' \
    || fail "the agent's container has HORTIX_ENROLL_TOKEN"
  grep -q 'agent starting' <<<"$(a docker logs "$(agent_cid)" 2>&1)" || fail "the agent did not start"
  ! grep -q 'hxa1\.' <<<"$(a docker logs "$(agent_cid)" 2>&1)" || fail "a token in the agent's log"
}

test_agent() {
  echo "== agent (ubuntu $1)"
  start_s3
  local hub_ip
  hub_ip="$(host_address)"
  # Agents upload to the target themselves: RustFS through the test host.
  write_config_vars '* * * * *' "$hub_ip:9000"
  # The hub: all-in-one with the gateway on the test host's address.
  role_converge -e "@$out/config-vars.json" -e "hortix_grpc_public_addr=$hub_ip:8443" \
    -e "{\"hortix_grpc_bind\": [\"$hub_ip\"]}"
  python3 -c 'import json, sys; print(json.dumps({"hortix_mode": "agent", "hortix_hub_url": sys.argv[1] + ":8443"}))' \
    "$hub_ip" >"$out/agent-vars.json"

  # Check mode on a fresh agent host (with Docker): no token, nothing written.
  start_agent "$1"
  agent_converge -e test_hortix=false
  local used
  used="$(used_tokens)"
  local tokens
  tokens="$(hx token list | wc -l)"
  agent_converge --check -e hortix_enroll_hub=hortixhost
  [ "$(hx token list | wc -l)" = "$tokens" ] || fail "check mode created a token"
  a test ! -e "$app_dir" || fail "check mode wrote $app_dir"

  # Enrolled through hortix_enroll_hub: one token used up on the hub.
  agent_converge -e hortix_enroll_hub=hortixhost
  expect_enrolled
  [ "$(used_tokens)" = "$((used + 1))" ] || fail "no used-up token on the hub"
  tokens="$(hx token list | wc -l)"
  agent_converge_unchanged -e hortix_enroll_hub=hortixhost
  [ "$(hx token list | wc -l)" = "$tokens" ] || fail "the rerun created a token"

  # A labelled container on the agent host gets backed up by the hub's policy.
  a docker rm -f demo >/dev/null 2>&1 || true
  a docker run --detach --name=demo --label=hortix.job=agentdemo --label=hortix.volumes=demo-data \
    -v demo-data:/data --entrypoint=sleep "noixdev/hortix:$version" infinity >/dev/null
  a docker exec demo sh -c 'echo hortix-agent-demo >/data/file'
  wait_archive agentdemo 300

  # Docker restarted on the agent host: the rerun changes nothing.
  a systemctl restart docker
  agent_converge_unchanged -e hortix_enroll_hub=hortixhost

  # A fresh agent host with a token from hortix token create.
  start_agent "$1"
  local token
  token="$(hx token create --ttl 1h 2>/dev/null)"
  secrets+=("$token")
  agent_converge -e "hortix_enroll_token=$token"
  expect_enrolled

  # A fresh agent host with an expired token: refused with the hub's address
  # and the agent's last log line, enroll.env removed; a fresh token enrolls.
  start_agent "$1"
  token="$(hx token create --ttl 1s 2>/dev/null)"
  secrets+=("$token")
  sleep 2
  agent_converge_fails -e "hortix_enroll_token=$token"
  grep -qF "$hub_ip:8443" "$out/converge.log" || { cat "$out/converge.log" >&2; fail "the failure lacks the hub's address"; }
  grep -q 'enroll' "$out/converge.log" || { cat "$out/converge.log" >&2; fail "the failure lacks the agent's log line"; }
  a test ! -e "$app_dir/enroll.env" || fail "enroll.env is left after the failure"
  token="$(hx token create --ttl 1h 2>/dev/null)"
  secrets+=("$token")
  agent_converge -e "hortix_enroll_token=$token"
  expect_enrolled

  # A fresh agent host whose hub does not answer within the start timeout
  # (an address that drops the connection): refused with the hub's address,
  # the agent's container removed (it holds the token), enroll.env gone.
  start_agent "$1"
  token="$(hx token create --ttl 1h 2>/dev/null)"
  secrets+=("$token")
  agent_converge_fails -e "hortix_enroll_token=$token" -e hortix_hub_url=192.0.2.1:8443 -e hortix_start_timeout=6
  grep -qF "192.0.2.1:8443" "$out/converge.log" || { cat "$out/converge.log" >&2; fail "the slow enrollment lacks the hub's address"; }
  [ -z "$(agent_cid)" ] || fail "the container of the agent that did not enroll is left (its configuration holds the token)"
  a test ! -e "$app_dir/enroll.env" || fail "enroll.env is left after the slow enrollment"

  docker rm -f -v "$agent" >/dev/null 2>&1 || true
  agent=
  remove_hortix
}

# host_address: the test host's address on Docker's network, where agents
# on other networks reach RustFS (port 9000) and the hub.
host_address() {
  local ip
  ip="$(docker inspect --format '{{range .NetworkSettings.Networks}}{{.IPAddress}} {{end}}' "$host" | cut -d' ' -f1)"
  [[ "$ip" =~ ^[0-9.]+$ ]] || fail "the test host has no address: $ip"
  echo "$ip"
}

# write_standalone_vars <recipient> [target name] [discovery interval]: a
# standalone agent with RustFS as target, a policy every minute and the
# recipient's key; as a JSON file for -e @. Its container is not on the
# Traefik network: RustFS through the test host's address.
write_standalone_vars() {
  env "RECIPIENT=$1" "TARGET_NAME=${2:-Test S3}" "INTERVAL=${3:-}" "ENDPOINT=$(host_address):9000" python3 -c '
import json, os
config = {
  "targets": [{"id": "s3", "name": os.environ["TARGET_NAME"], "type": "s3", "s3": {
    "endpoint": os.environ["ENDPOINT"], "region": "us-east-1", "bucket": "hortix-test",
    "path_style": True, "insecure": True,
    "access_key": "${S3_ACCESS_KEY}", "secret_key_file": "/run/secrets/s3_secret"}}],
  "policies": [{"id": "test", "name": "Test", "default": True, "schedule": "* * * * *",
                "targets": ["s3"], "retention": {"keep_last": 3}}],
  "encryption": {"recipients": [os.environ["RECIPIENT"]]}}
if os.environ["INTERVAL"]:
    config["agent"] = {"discovery_interval": os.environ["INTERVAL"]}
print(json.dumps({"hortix_mode": "standalone", "hortix_config": config}))' >"$out/standalone-vars.json"
}

test_standalone() {
  echo "== standalone (ubuntu $1)"
  start_s3
  # An age identity on the test host; its recipient encrypts the archives.
  h rm -rf /tmp/hortix-id
  h mkdir -m 0700 /tmp/hortix-id
  local recipient
  recipient="$(h docker run --rm -v /tmp/hortix-id:/out "noixdev/hortix:$version" keygen --out /out/identity)"
  [[ "$recipient" == age1* ]] || fail "hortix keygen printed no recipient: $recipient"
  write_standalone_vars "$recipient"
  role_converge -e "@$out/standalone-vars.json"
  role_converge_unchanged -e "@$out/standalone-vars.json"
  expect_in_log "runs as standalone"
  [ -z "$(h docker port "$(hortix_cid)")" ] || fail "a standalone agent publishes ports"
  h docker inspect -f '{{range .Mounts}}{{println .Source}}{{end}}' "$(hortix_cid)" | grep -q docker.sock \
    || fail "the standalone agent lacks the Docker socket"
  ! hortix_env_of | grep -q '^HORTIX_HUB_URL=' || fail "a standalone agent has HORTIX_HUB_URL"

  # A labelled container gets an archive the identity opens.
  start_demo standalonedemo
  wait_archive standalonedemo 240
  local key
  key="$(aws_s3 s3 ls --recursive s3://hortix-test/ | awk '/\/standalonedemo\// {print $4; exit}')"
  # hortix archive reads its target from HORTIX_S3_*, not hortix.yml: the
  # archive is fetched and opened as a local file.
  h docker run --rm --network=proxy -v /tmp/hortix-id:/work --env=AWS_ACCESS_KEY_ID=hortixtest \
    "--env=AWS_SECRET_ACCESS_KEY=$s3_secret" --env=AWS_DEFAULT_REGION=us-east-1 amazon/aws-cli:2.31.0 \
    --endpoint-url=http://s3.test:9000 s3 cp "s3://hortix-test/$key" /work/archive.age >/dev/null
  h docker run --rm -v /tmp/hortix-id:/work "noixdev/hortix:$version" \
    archive inspect /work/archive.age --identity /work/identity >"$out/inspect.txt" 2>&1 \
    || { cat "$out/inspect.txt" >&2; fail "the identity does not open $key"; }
  grep -Eq '^Job: +standalonedemo' "$out/inspect.txt" || { cat "$out/inspect.txt" >&2; fail "the archive is not of the job standalonedemo"; }

  # A changed target: reloaded, the container keeps running.
  local before
  before="$(cid_started)"
  write_standalone_vars "$recipient" "Test S3 renamed"
  role_converge -e "@$out/standalone-vars.json"
  [ "$(cid_started)" = "$before" ] || fail "a target change restarted the standalone agent"
  grep -q 'config reloaded' <<<"$(h docker logs "$(hortix_cid)" 2>&1)" || fail "the standalone agent did not reload"
  h docker exec "$(hortix_cid)" cat /etc/hortix/hortix.yml | grep -qF 'Test S3 renamed' \
    || fail "the standalone agent does not see the new hortix.yml after the reload"
  role_converge_unchanged -e "@$out/standalone-vars.json"

  # agent.discovery_interval: recreated, the run names the key.
  write_standalone_vars "$recipient" "Test S3 renamed" 30s
  role_converge -e "@$out/standalone-vars.json"
  expect_in_log "agent.discovery_interval"
  [ "$(cid_started)" != "$before" ] || fail "a change of agent.discovery_interval did not recreate the standalone agent"
  role_converge_unchanged -e "@$out/standalone-vars.json"

  h docker rm -f demo >/dev/null
  h rm -rf /tmp/hortix-id
  remove_hortix
}

test_check_mode() {
  echo "== check_mode (ubuntu $1)"
  start_s3
  write_config_vars
  # A fresh host: no error, nothing written, no container.
  role_converge --check -e "@$out/config-vars.json"
  h test ! -e "$app_dir" || fail "check mode wrote $app_dir"
  [ -z "$(hortix_cid)" ] || fail "check mode created a container"

  # An installed one with a changed policy: reported, nothing touched.
  role_converge -e "@$out/config-vars.json"
  local before sums
  before="$(cid_started)"
  sums="$(h sh -c "cd $app_dir && find . -type f | sort | xargs sha256sum")"
  write_config_vars '*/5 * * * *'
  role_converge --check -e "@$out/config-vars.json"
  grep -Eq 'changed=[1-9]' "$out/converge.log" || { cat "$out/converge.log" >&2; fail "check mode does not report the change"; }
  [ "$(cid_started)" = "$before" ] || fail "check mode touched Hortix"
  [ "$(h sh -c "cd $app_dir && find . -type f | sort | xargs sha256sum")" = "$sums" ] || fail "check mode changed files in $app_dir"
  remove_hortix
}

# All scenarios by default; NOIXDEV_INFRA_HORTIX_TESTS="refusals" runs only
# these. A new scenario is a test_<name> function and one line in the case
# below.
all_scenarios="refusals allinone hub apply update agent standalone check_mode"
scenarios="${NOIXDEV_INFRA_HORTIX_TESTS:-$all_scenarios}"
for ubuntu in $releases; do
  out="$tests/output/hortix-$ubuntu"
  mkdir -p "$out"
  start_host "$ubuntu"
  for scenario in $scenarios; do
    case "$scenario" in
      refusals) test_refusals "$ubuntu" ;;
      allinone) test_allinone "$ubuntu" ;;
      hub) test_hub "$ubuntu" ;;
      apply) test_apply "$ubuntu" ;;
      update) test_update "$ubuntu" ;;
      agent) test_agent "$ubuntu" ;;
      standalone) test_standalone "$ubuntu" ;;
      check_mode) test_check_mode "$ubuntu" ;;
      *) fail "unknown scenario $scenario ($all_scenarios)" ;;
    esac
  done
  cleanup
done

noix_done
echo "== all hortix tests passed"
