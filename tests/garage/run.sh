#!/usr/bin/env bash
# End-to-end test of the garage role on a throwaway systemd host per Ubuntu
# release, with Docker inside (the docker role) and the traefik role in front
# (plain HTTP on 127.0.0.1: the entrypoint s3 on port 80 and admin on 8080;
# vars.yml). s3.garage.test and garage-ui.garage.test resolve to 127.0.0.1 on
# the test host; the AWS CLI runs there as the S3 client.
#   refusals  settings the role must refuse: each run fails with its message
#             and leaves no /opt/garage
# Every converge runs at -v, and its output must not hold a test secret; every
# successful converge of a scenario is repeated and must change nothing.
#
# GARAGE_UBUNTU selects the releases (default "24.04 26.04");
# NOIXDEV_INFRA_GARAGE_TESTS selects scenarios (see the end of the file);
# KEEP=1 leaves the test hosts running.
# The single-quoted scripts expand inside the test host, not here.
# shellcheck disable=SC2016
set -euo pipefail

here="$(cd "$(dirname "$0")" && pwd)"
tests="$(dirname "$here")"
root="$(dirname "$tests")"
# Each release writes to tests/output/garage-<release> (set in the loop at
# the end), so tests/all.sh can run the entries garage-24.04 and garage-26.04
# at the same time.
out="$tests/output/garage"
releases="${GARAGE_UBUNTU:-24.04 26.04}"
host=

app_dir=/opt/garage

# Generated for this run, so that no test secret lives in the repository.
rpc_secret="$(openssl rand -hex 32)"
admin_token="$(openssl rand -base64 32)"
# No converge's output may hold one of these.
secrets=("$rpc_secret" "$admin_token")

cleanup() {
  [ "${KEEP:-0}" = 1 ] || [ -z "$host" ] || docker rm -f -v "$host" >/dev/null 2>&1 || true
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

# The secrets every role run needs, in a file of mode 0600.
write_role_vars() {
  (
    umask 077
    env "RPC=$rpc_secret" "TOKEN=$admin_token" python3 -c '
import json, os
print(json.dumps({"test_garage": True, "garage_rpc_secret": os.environ["RPC"],
                  "garage_admin_token": os.environ["TOKEN"]}))' >"$out/role-vars.json"
  )
}
# role_converge [-e ...]: the host's playbook with the role; the variants as above.
role_converge() { converge -e "@$out/role-vars.json" "$@"; }
role_converge_unchanged() { converge_unchanged -e "@$out/role-vars.json" "$@"; }
role_converge_fails() { converge_fails -e "@$out/role-vars.json" "$@"; }

# start_host <ubuntu>: a fresh systemd host with Docker and Traefik.
start_host() {
  local ubuntu="$1"
  host="noixdev-garage-$ubuntu"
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
  h sh -c 'echo "127.0.0.1 s3.garage.test garage-ui.garage.test" >>/etc/hosts'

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
  refused "garage_rpc_secret" -e garage_rpc_secret=
  refused "garage_rpc_secret" -e garage_rpc_secret=short
  refused "garage_admin_token" -e garage_admin_token=
  refused "garage_admin_token" -e '{"garage_admin_token": "has space and is long enough to pass the length"}'
  refused "garage_version" -e garage_version=latest
  refused "garage_version" -e garage_version=v2.4.0
  refused "garage_version" -e garage_version=v1.3.1
  refused "garage_hostname" -e garage_hostname=
  refused "garage_traefik_entrypoints" -e '{"garage_traefik_entrypoints": []}'
  refused "garage_traefik_ui_entrypoints" -e garage_ui_hostname=garage-ui.garage.test
  refused "garage_db_engine" -e garage_db_engine=rocksdb
  refused "garage_capacity" -e garage_capacity=lots
  refused "garage_admin_local_port" -e '{"garage_admin_local_port": 70000}'
  # The messages of garage_check come through as they are.
  refused "garage_buckets entry 'Ab'" -e '{"garage_buckets": [{"name": "Ab"}]}'
  refused "garage_keys entry 'app': secret" \
    -e '{"garage_keys": [{"name": "app", "id": "GKaaaaaaaaaaaaaaaaaaaaaaaa", "secret": "x"}]}'
}

# All scenarios by default; NOIXDEV_INFRA_GARAGE_TESTS="refusals" runs only
# these. A new scenario is a test_<name> function and one line in the case
# below.
all_scenarios="refusals"
scenarios="${NOIXDEV_INFRA_GARAGE_TESTS:-$all_scenarios}"
for ubuntu in $releases; do
  out="$tests/output/garage-$ubuntu"
  mkdir -p "$out"
  start_host "$ubuntu"
  for scenario in $scenarios; do
    case "$scenario" in
      refusals) test_refusals "$ubuntu" ;;
      *) fail "unknown scenario $scenario ($all_scenarios)" ;;
    esac
  done
  cleanup
done

noix_done
echo "== all garage tests passed"
