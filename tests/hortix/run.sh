#!/usr/bin/env bash
# End-to-end test of the hortix role on a throwaway systemd host per Ubuntu
# release, with Docker inside (the docker role) and the traefik role in front
# (plain HTTP on 127.0.0.1: the entrypoint web on port 80 and internal on
# 8081; vars.yml). hortix.test resolves to 127.0.0.1 on the test host.
#   refusals  settings the role must refuse: each run fails with its message
#             and leaves no /opt/hortix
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

# Generated for this run, so that no test secret lives in the repository.
secret_key="$(openssl rand -hex 32)"
s3_secret="$(openssl rand -hex 20)"
admin_password="$(openssl rand -hex 16)"
# No converge's output may hold one of these.
secrets=("$secret_key" "$s3_secret" "$admin_password")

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
}

# All scenarios by default; NOIXDEV_INFRA_HORTIX_TESTS="refusals" runs only
# these. A new scenario is a test_<name> function and one line in the case
# below.
all_scenarios="refusals"
scenarios="${NOIXDEV_INFRA_HORTIX_TESTS:-$all_scenarios}"
for ubuntu in $releases; do
  out="$tests/output/hortix-$ubuntu"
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
echo "== all hortix tests passed"
