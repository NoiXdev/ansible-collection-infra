#!/usr/bin/env bash
# End-to-end test of the teamspeak role (TeamSpeak 3 and 6) on a throwaway
# systemd Ubuntu host with Docker (the docker role), one fresh host per
# scenario group:
#   refusals  bad settings fail before any change, nothing is created.
# Every successful converge is repeated and must change nothing.
#
# NOIXDEV_INFRA_TEAMSPEAK_TESTS selects scenario groups (default: all of
# "refusals").
# The single-quoted scripts expand inside the container, not here.
# shellcheck disable=SC2016
set -euo pipefail

here="$(cd "$(dirname "$0")" && pwd)"
tests="$(dirname "$here")"
root="$(dirname "$tests")"
host="${NOIXDEV_INFRA_TEAMSPEAK_TEST_HOST:-noixdev-infra-teamspeak-test}"
out="$tests/output/teamspeak"
ubuntu=24.04
dir=/opt/teamspeak
password1="$(sed -n 's/^teamspeak_query_admin_password: *//p' "$here/vars.yml")"
apikey1="$(sed -n 's/^teamspeak_query_api_key: *//p' "$here/vars.yml")"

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
play() {
  local noix_cache_play=() && noix_cache_array noix_cache_play noix_cache_play_args
  ansible-playbook -i "$here/inventory.yml" -e "test_host=$host" ${noix_cache_play[@]+"${noix_cache_play[@]}"} "$@"
}
# converge NAME [ansible args]: the role, which must pass, and again, which
# must change nothing; the first run's output goes to $out/NAME.log.
converge() {
  local name="$1"
  shift
  play "$here/converge.yml" "$@" >"$out/$name.log" 2>&1 || { cat "$out/$name.log" >&2; fail "converge $name failed"; }
  play "$here/converge.yml" "$@" >"$out/$name-again.log" 2>&1 || { cat "$out/$name-again.log" >&2; fail "converge $name failed the second time"; }
  grep -Eq 'changed=0 +unreachable=0 +failed=0' "$out/$name-again.log" \
    || { cat "$out/$name-again.log" >&2; fail "converge $name changed something the second time"; }
}
# refused NAME MESSAGE [ansible args]: the role fails with MESSAGE and changes
# nothing (no directory); no test secret is in the log.
refused() {
  local name="$1" message="$2"
  shift 2
  if play "$here/converge.yml" "$@" >"$out/$name.log" 2>&1; then
    fail "converge $name succeeded but must fail"
  fi
  grep -qF -- "$message" "$out/$name.log" || { cat "$out/$name.log" >&2; fail "$name.log lacks: $message"; }
  ! grep -qF -- "$password1" "$out/$name.log" || fail "$name: the query password is in the log"
  ! grep -qF -- "$apikey1" "$out/$name.log" || fail "$name: the API key is in the log"
  hx test ! -e "$dir" || fail "$name: $dir was created"
  echo "   $name: refused"
}

# start_host: a fresh systemd host with Docker; inner Docker on anonymous
# volumes, which "docker rm -v" removes with the host.
start_host() {
  docker build -q --build-arg "UBUNTU=$ubuntu" -t "noixdev-infra-host:$ubuntu" "$tests/host" >/dev/null
  docker rm -f -v "$host" >/dev/null 2>&1 || true
  noix_cache_run=() && noix_cache_array noix_cache_run noix_cache_run_args
  docker run -d --privileged --cgroupns=host -v /sys/fs/cgroup:/sys/fs/cgroup:rw \
    --tmpfs /run --tmpfs /run/lock -v /var/lib/docker -v /var/lib/containerd \
    --name "$host" ${noix_cache_run[@]+"${noix_cache_run[@]}"} "noixdev-infra-host:$ubuntu" >/dev/null
  noix_cache_host_setup "$host"
  until (hx systemctl is-system-running 2>/dev/null || true) | grep -Eq "running|degraded"; do sleep 1; done
  # The image's policy-rc.d (exit 101) keeps package scripts from starting
  # services; servers have none.
  hx rm -f /usr/sbin/policy-rc.d
  play "$here/prepare.yml" >"$out/prepare.log" 2>&1 || { cat "$out/prepare.log" >&2; fail "prepare failed"; }
}

test_refusals() {
  echo "== refusals: bad settings fail before any change"
  start_host
  local ed
  for ed in ts3 ts6; do
    echo "-- $ed"
    refused "$ed-license" "teamspeak_license_accepted" -e teamspeak_edition=$ed -e teamspeak_license_accepted=false
    refused "$ed-version-latest" "teamspeak_version" -e teamspeak_edition=$ed -e teamspeak_version=latest
    refused "$ed-password-missing" "teamspeak_query_admin_password" -e teamspeak_edition=$ed -e teamspeak_query_admin_password=
    refused "$ed-password-space" "teamspeak_query_admin_password" -e teamspeak_edition=$ed -e '{"teamspeak_query_admin_password": "has space"}'
    refused "$ed-password-quote" "teamspeak_query_admin_password" -e teamspeak_edition=$ed -e '{"teamspeak_query_admin_password": "has\"quote"}'
    refused "$ed-allowlist" "teamspeak_query_allowlist" -e teamspeak_edition=$ed -e '{"teamspeak_query_allowlist": ["10.0.0.300/8"]}'
    refused "$ed-mountpoint" "teamspeak_data_dir" -e teamspeak_edition=$ed -e teamspeak_data_dir_mountpoint=true
    # Valid settings pass the checks (secrets with $, # and % are fine); until
    # later tasks add the state, the role then stops and changes nothing.
    converge "$ed-valid" -e teamspeak_edition=$ed -e '{"teamspeak_query_admin_password": "a$b#c%d", "teamspeak_query_api_key": "k$e#y%1", "teamspeak_query_allowlist": ["192.0.2.0/24", "2001:db8::/32"]}'
    hx test ! -e "$dir" || fail "$ed-valid: $dir was created"
  done
  refused edition "teamspeak_edition" -e teamspeak_edition=ts5
  refused ts3-version-old "teamspeak_version" -e teamspeak_edition=ts3 -e teamspeak_version=3.12.1
  refused ts6-version-major "teamspeak_version" -e teamspeak_edition=ts6 -e teamspeak_version=6.x
  refused ts6-version-5 "teamspeak_version" -e teamspeak_edition=ts6 -e teamspeak_version=5.0.0
  refused ts6-apikey-missing "teamspeak_query_api_key" -e teamspeak_edition=ts6 -e teamspeak_query_api_key=
  if [ "$(hx docker info -f '{{.Architecture}}')" = x86_64 ]; then
    echo "   ts3-emulation: skipped (an x86_64 test machine)"
  else
    refused ts3-emulation "teamspeak_ts3_allow_emulation" -e teamspeak_edition=ts3 -e teamspeak_ts3_allow_emulation=false
  fi
}

# All groups by default; NOIXDEV_INFRA_TEAMSPEAK_TESTS="refusals" runs only it.
scenarios="${NOIXDEV_INFRA_TEAMSPEAK_TESTS:-refusals}"
for s in $scenarios; do
  case "$s" in
    refusals) "test_$s" ;;
    *) fail "unknown scenario group $s (refusals)" ;;
  esac
done
echo "== all teamspeak tests passed"
noix_done
