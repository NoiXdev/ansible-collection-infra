#!/usr/bin/env bash
# End-to-end test of the teamspeak role (TeamSpeak 3 and 6) on a throwaway
# systemd Ubuntu host with Docker (the docker role), one fresh host per
# scenario group:
#   refusals  bad settings fail before any change, nothing is created.
#   install   per edition at the previous version: a port in use is refused,
#             the privilege key is handed out once (root-only) and never
#             reaches a log, the query logs in with the role's credentials,
#             voice and file transfer public, the queries on 127.0.0.1, no
#             secret in compose.yaml.
#   reconfigure  per edition: a new admin password / API key (also one with
#             $, # and %), the query allowlist, the TS3 license file and the
#             TS6 license end warning, all in place on a running server.
# Every successful converge is repeated and must change nothing.
#
# NOIXDEV_INFRA_TEAMSPEAK_TESTS selects scenario groups (default: all of
# "refusals install reconfigure").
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

# The previous versions: installs start there, the update goes to the
# default.
previous_ts3=3.13.8
previous_ts6=6.0.0-beta13.1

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
  docker cp "$here/client.py" "$host:/root/client.py" >/dev/null
}

# query_port EDITION: the host port of the plaintext query the role speaks.
query_port() { if [ "$1" = ts3 ]; then echo 10011; else echo 10080; fi; }
# secret_of EDITION: the test secret the query logs in with.
secret_of() { if [ "$1" = ts3 ]; then echo "$password1"; else echo "$apikey1"; fi; }
# client EDITION SECRET COMMAND [ARGS]: the suite's query client in the host.
client() {
  local ed="$1" secret="$2"
  shift 2
  docker exec -e "TEAMSPEAK_QUERY_SECRET=$secret" "$host" python3 /root/client.py \
    --edition "$ed" --port "$(query_port "$ed")" "$@"
}
# no_secrets: no log of the suite holds a test secret, the privilege key (when
# given) or a line of the server's log with a privilege key.
no_secrets() {
  local key="${1:-}" f
  for f in "$out"/*.log; do
    ! grep -qF -- "$password1" "$f" || fail "$f holds the query password"
    ! grep -qF -- "$apikey1" "$f" || fail "$f holds the API key"
    ! grep -qF -- "token=" "$f" || fail "$f holds a privilege key line (token=)"
  done
  [ -z "$key" ] || ! grep -rqF -- "$key" "$out" || fail "the privilege key is in a file of $out"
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
  done
  # A network of the project's name that the role did not create.
  for ed in ts3 ts6; do
    hx docker network create teamspeak_teamspeak >/dev/null
    refused "$ed-foreign-network" "teamspeak_teamspeak" -e teamspeak_edition=$ed
    hx docker network rm teamspeak_teamspeak >/dev/null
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

test_install() {
  local ed version port key line
  for ed in ts3 ts6; do
    echo "== install $ed: first install at the previous version"
    start_host
    if [ "$ed" = ts3 ]; then version="$previous_ts3"; else version="$previous_ts6"; fi
    port="$(query_port "$ed")"

    # Review Focus 1: the old server of a move still holds the voice port.
    hx setsid -f python3 -c 'import socket, time
s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
s.bind(("0.0.0.0", 9987))
time.sleep(86400)' >/dev/null 2>&1
    until hx ss -Hlnu | grep -q ':9987 '; do sleep 1; done
    refused "$ed-port-in-use" "port 9987/udp (teamspeak_voice_port) is in use" \
      -e teamspeak_edition=$ed -e teamspeak_version=$version
    hx pkill -f 'sleep.86400'
    while hx ss -Hlnu | grep -q ':9987 '; do sleep 1; done

    converge "$ed-install" -e teamspeak_edition=$ed -e teamspeak_version=$version

    [ "$(hx stat -c '%U:%G %a' "$dir/admin-privilege-key.txt")" = "root:root 600" ] \
      || fail "$ed: admin-privilege-key.txt is not root:root 600"
    key="$(hx cat "$dir/admin-privilege-key.txt")"
    [ -n "$key" ] || fail "$ed: admin-privilege-key.txt is empty"
    [ "$(hx stat -c '%U:%G %a' "$dir/teamspeak.env")" = "root:root 600" ] \
      || fail "$ed: teamspeak.env is not root:root 600"
    ! hx grep -qF -- "$password1" "$dir/compose.yaml" || fail "$ed: the query password is in compose.yaml"
    ! hx grep -qF -- "$apikey1" "$dir/compose.yaml" || fail "$ed: the API key is in compose.yaml"
    [ "$(hx cat "$dir/edition")" = "$ed" ] || fail "$ed: the edition record is not $ed"
    [ "$(hx cat "$dir/version")" = "$version" ] || fail "$ed: the version record is not $version"
    echo "   $ed: privilege key root:root 600, env file root:root 600, records $ed $version"

    client "$ed" "$(secret_of "$ed")" login-ok || fail "$ed: the query does not log in with the role's credentials"
    ! client "$ed" wrong-secret-Zz9 login-ok 2>/dev/null || fail "$ed: the query logs in with a wrong secret"
    echo "   $ed: the query logs in with the role's credentials, not with a wrong one"

    hx docker port teamspeak-teamspeak-1 >"$out/$ed-ports.txt"
    for line in "9987/udp -> 0.0.0.0:9987" "30033/tcp -> 0.0.0.0:30033" "10022/tcp -> 127.0.0.1:10022" \
      "$port/tcp -> 127.0.0.1:$port"; do
      grep -qxF -- "$line" "$out/$ed-ports.txt" || { cat "$out/$ed-ports.txt" >&2; fail "$ed: no port $line"; }
    done
    ! grep -E "^(10022|$port)/tcp -> " "$out/$ed-ports.txt" | grep -vqF -- "-> 127.0.0.1:" \
      || { cat "$out/$ed-ports.txt" >&2; fail "$ed: a query port is published beyond 127.0.0.1"; }
    echo "   $ed: voice and file transfer on every address, the queries on 127.0.0.1 only"

    # Review Focus 2: the owner deleted the key after using it.
    hx rm "$dir/admin-privilege-key.txt"
    converge "$ed-key-deleted" -e teamspeak_edition=$ed -e teamspeak_version=$version
    hx test ! -e "$dir/admin-privilege-key.txt" || fail "$ed: admin-privilege-key.txt was written again"
    echo "   $ed: a deleted privilege key stays deleted"

    no_secrets "$key"
    echo "   $ed: no secret, privilege key or token line in the logs"
  done
}

# creds EDITION SECRET: the -e JSON that sets the edition's query secret.
creds() {
  if [ "$1" = ts3 ]; then
    printf '{"teamspeak_query_admin_password": "%s"}' "$2"
  else
    printf '{"teamspeak_query_api_key": "%s"}' "$2"
  fi
}

test_reconfigure() {
  local ed cur new special allow
  for ed in ts3 ts6; do
    echo "== reconfigure $ed: credentials, allowlist, license"
    start_host
    allow="$dir/data/query_ip_allowlist.txt"
    cur="$(secret_of "$ed")"
    converge "$ed-rc-install" -e teamspeak_edition=$ed -e teamspeak_license_warn_days=0
    if [ "$ed" = ts6 ]; then
      ! grep -qF "TeamSpeak 6 license" "$out/$ed-rc-install.log" || fail "$ed: a license warning with the warning switched off"
    fi

    # Spec case 3: a new secret, the old one stops working.
    new="ts-test-new-Kd2"
    converge "$ed-rc-secret" -e teamspeak_edition=$ed -e "$(creds "$ed" "$new")"
    client "$ed" "$new" login-ok || fail "$ed: the new secret does not log in"
    ! client "$ed" "$cur" login-ok 2>/dev/null || fail "$ed: the old secret still logs in"
    echo "   $ed: a new secret logs in, the old one does not"

    # Review Focus 3: $, # and % reach the server unchanged.
    special='ts-$x#%-Zq8'
    converge "$ed-rc-special" -e teamspeak_edition=$ed -e "$(creds "$ed" "$special")"
    client "$ed" "$special" login-ok || fail "$ed: the secret with \$, # and % does not log in"
    ! client "$ed" "$new" login-ok 2>/dev/null || fail "$ed: the previous secret still logs in"
    ! hx grep -qF -- 'Zq8' "$dir/compose.yaml" || fail "$ed: the secret is in compose.yaml"
    [ "$(hx stat -c '%U:%G %a' "$dir/teamspeak.env")" = "root:root 600" ] || fail "$ed: teamspeak.env is not root:root 600"
    echo "   $ed: a secret with \$, # and % logs in unchanged"
    cur="$special"

    # The allowlist: written with the fixed addresses, a removed address goes.
    converge "$ed-rc-allow" -e teamspeak_edition=$ed -e "$(creds "$ed" "$cur")" \
      -e '{"teamspeak_query_allowlist": ["192.0.2.10", "2001:db8::/32"]}'
    for line in 192.0.2.10 2001:db8::/32 127.0.0.1 ::1; do
      hx grep -qxF -- "$line" "$allow" || { hx cat "$allow" >&2; fail "$ed: $line is not in the allowlist"; }
    done
    [ "$(hx grep -c . "$allow")" = 5 ] || { hx cat "$allow" >&2; fail "$ed: the allowlist has not 5 lines (4 + the gateway)"; }
    client "$ed" "$cur" login-ok || fail "$ed: the query does not log in after the allowlist change"
    converge "$ed-rc-allow-less" -e teamspeak_edition=$ed -e "$(creds "$ed" "$cur")" \
      -e '{"teamspeak_query_allowlist": ["192.0.2.10"]}'
    ! hx grep -qxF -- 2001:db8::/32 "$allow" || fail "$ed: the removed address is still in the allowlist"
    hx grep -qxF -- 192.0.2.10 "$allow" || fail "$ed: the kept address left the allowlist"
    [ "$(hx grep -c . "$allow")" = 4 ] || { hx cat "$allow" >&2; fail "$ed: the allowlist has not 4 lines"; }
    echo "   $ed: the allowlist holds the fixed addresses, the gateway and the owner's; a removed one goes"

    if [ "$ed" = ts3 ]; then
      converge "$ed-rc-license" -e teamspeak_edition=$ed -e "$(creds "$ed" "$cur")" \
        -e "teamspeak_license_file=$here/fixtures/licensekey.dat"
      [ "$(hx stat -c '%u:%g %a' "$dir/data/licensekey.dat")" = "9987:9987 600" ] || fail "$ed: licensekey.dat is not 9987:9987 600"
      [ "$(hx cat "$dir/data/licensekey.dat")" = "$(cat "$here/fixtures/licensekey.dat")" ] || fail "$ed: licensekey.dat differs from the fixture"
      echo "   $ed: licensekey.dat is 9987:9987 600 with the fixture's content"
    else
      converge "$ed-rc-warn" -e teamspeak_edition=$ed -e "$(creds "$ed" "$cur")" -e teamspeak_license_warn_days=100000
      # beta14's end date; the warning says "ends" before it and "ended" after it.
      grep -qE "TeamSpeak 6 license (ends|ended) on 2027-02-01" "$out/$ed-rc-warn.log" \
        || { cat "$out/$ed-rc-warn.log" >&2; fail "$ed: no license warning with the end date"; }
      grep -qF "Update to the next beta" "$out/$ed-rc-warn.log" || fail "$ed: the warning does not say what to do"
      echo "   $ed: the license end date 2027-02-01 is warned about, the run succeeds"
    fi
    no_secrets
  done
}

# All groups by default; NOIXDEV_INFRA_TEAMSPEAK_TESTS="refusals" runs only it.
scenarios="${NOIXDEV_INFRA_TEAMSPEAK_TESTS:-refusals install reconfigure}"
for s in $scenarios; do
  case "$s" in
    refusals | install | reconfigure) "test_$s" ;;
    *) fail "unknown scenario group $s (refusals install reconfigure)" ;;
  esac
done
echo "== all teamspeak tests passed"
noix_done
