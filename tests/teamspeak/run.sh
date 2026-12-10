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
#   update    per edition: the update from the previous version takes a
#             snapshot and keeps a channel, a snapshot restored brings the
#             previous version back, a downgrade, an edition switch (also with
#             a lost record) and a data directory of a server the role did
#             not install are refused, old snapshots are pruned, a failed
#             update (a missing tag, or a server that does not start) leaves
#             the previous version running, an interrupted update is refused
#             until it is restored or cleaned up.
#   import    per edition: the data of a stopped installation (another owner,
#             files 0600, the old names of the query lists) imported once into
#             a fresh one with its channel and file, no privilege key; later
#             imports are ignored; an import into an installation, of the
#             other edition's data, of a missing or unsafe source or with
#             another license file is refused; a failed import keeps its
#             marker and later runs refuse.
# Every successful converge is repeated and must change nothing.
#
# NOIXDEV_INFRA_TEAMSPEAK_TESTS selects scenario groups (default: all of
# "refusals install reconfigure update import").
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
current_ts6=6.0.0-beta14
# Every TS6 beta before the default carries a license that has ended, and such
# a server exits at its start ("The default license has expired"). While that
# holds (1), the test host gets the default's image under the previous tag:
# the update between the two tags (records, snapshot, rollback, downgrade)
# runs as with two versions, only the server's own migration between two
# betas is not seen. Set 0 when the previous beta still starts.
previous_ts6_from_current=1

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
# fatal_msg LOG: the message of the failure that stopped the run (the last
# fatal or failed result line; task names, also of skipped tasks, are not in
# it).
fatal_msg() { grep -E '^(fatal|failed): ' "$1" | tail -n 1 | sed -n 's/.*"msg": "//p'; }
# refused NAME MESSAGE [ansible args]: the role fails with MESSAGE and changes
# nothing (no directory); no test secret is in the log.
refused() {
  local name="$1" message="$2"
  shift 2
  if play "$here/converge.yml" "$@" >"$out/$name.log" 2>&1; then
    fail "converge $name succeeded but must fail"
  fi
  fatal_msg "$out/$name.log" | grep -qF -- "$message" || { cat "$out/$name.log" >&2; fail "$name: the failure lacks: $message"; }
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
  if [ "$previous_ts6_from_current" = 1 ]; then
    hx docker pull -q "$(image_of ts6):$current_ts6" >/dev/null || fail "could not pull TS6 $current_ts6"
    hx docker tag "$(image_of ts6):$current_ts6" "$(image_of ts6):$previous_ts6"
  fi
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

    # Not an assertion: where the server's own logs (<data>/logs/) hold the
    # privilege key, the README says so. Only file names are printed.
    hx sh -c "grep -rl -- 'token=' $dir/data/logs 2>/dev/null || true" >"$out/$ed-serverlog-token-files.txt"
    if [ -s "$out/$ed-serverlog-token-files.txt" ]; then
      echo "   $ed: the server's own logs hold a privilege key line, in: $(sed 's|.*/||' "$out/$ed-serverlog-token-files.txt" | tr '\n' ' ')"
    else
      echo "   $ed: the server's own logs hold no privilege key line"
    fi
    hx sh -c "grep -rlF -- '$key' $dir/data/logs 2>/dev/null || true" >"$out/$ed-serverlog-key-files.txt"
    if [ -s "$out/$ed-serverlog-key-files.txt" ]; then
      echo "   $ed: the privilege key itself is in the server's own logs"
    else
      echo "   $ed: the privilege key itself is not in the server's own logs"
    fi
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

# once NAME [ansible args]: the role once, which must pass (a run that must
# not be repeated, such as a restore); the output goes to $out/NAME.log.
once() {
  local name="$1"
  shift
  play "$here/converge.yml" "$@" >"$out/$name.log" 2>&1 || { cat "$out/$name.log" >&2; fail "converge $name failed"; }
}
# fails NAME MESSAGE [ansible args]: the role once, which must fail with
# MESSAGE.
fails() {
  local name="$1" message="$2"
  shift 2
  if play "$here/converge.yml" "$@" >"$out/$name.log" 2>&1; then
    fail "converge $name succeeded but must fail"
  fi
  fatal_msg "$out/$name.log" | grep -qF -- "$message" || { cat "$out/$name.log" >&2; fail "$name: the failure lacks: $message"; }
}
# fingerprint: what a refused run must leave as it is: the container (its id,
# state, start time and image), the database, the records, the compose file
# and the entries of $dir and its snapshots.
fingerprint() {
  hx sh -c 'set -e
    docker inspect -f "{{.Id}} {{.State.Status}} {{.State.StartedAt}} {{.Config.Image}}" teamspeak-teamspeak-1
    sha256sum "$1"/data/*.sqlitedb "$1"/compose.yaml
    for f in edition version restored-snapshot; do if [ -e "$1/$f" ]; then sha256sum "$1/$f"; fi; done
    ls -la --time-style=full-iso "$1"
    if [ -d "$1"/snapshots ]; then ls -la --time-style=full-iso "$1"/snapshots; fi' sh "$dir"
}
# refused_here NAME MESSAGE [ansible args]: on an installed host, the role
# fails with MESSAGE and changes nothing (fingerprint).
refused_here() {
  local name="$1" message="$2" before
  shift 2
  before="$(fingerprint)"
  fails "$name" "$message" "$@"
  [ "$(fingerprint)" = "$before" ] || { fingerprint >&2; fail "$name: the refused run changed the installation"; }
  echo "   $name: refused, nothing changed"
}
# unchanged NAME [ansible args]: a converge whose first run changes nothing
# either.
unchanged() {
  local name="$1"
  shift
  converge "$name" "$@"
  grep -Eq 'changed=0 +unreachable=0 +failed=0' "$out/$name.log" \
    || { cat "$out/$name.log" >&2; fail "converge $name changed something"; }
}
# snapshots: the snapshot directories, oldest first.
snapshots() { hx sh -c 'ls -1 "$1"/snapshots | grep -E "^[0-9]{8}T[0-9]{6}Z-.*-to-.*[0-9]$" || true' sh "$dir"; }
# image: the image the server runs.
image() { hx docker inspect -f '{{.Config.Image}}' teamspeak-teamspeak-1; }
image_of() { if [ "$1" = ts3 ]; then echo docker.io/library/teamspeak; else echo docker.io/teamspeaksystems/teamspeak6-server; fi; }
# runs_healthy EDITION VERSION: the record and the container say VERSION, the
# query logs in, the channel made before the first update is there, and no
# update is in progress.
runs_healthy() {
  local ed="$1" version="$2"
  [ "$(hx cat "$dir/version")" = "$version" ] || fail "$ed: the version record is $(hx cat "$dir/version"), not $version"
  [ "$(image)" = "$(image_of "$ed"):$version" ] || fail "$ed: the server runs $(image), not $version"
  client "$ed" "$(secret_of "$ed")" login-ok || fail "$ed: the query does not log in at $version"
  client "$ed" "$(secret_of "$ed")" channelexists keep-me || fail "$ed: the channel keep-me is gone at $version"
  hx test ! -e "$dir/update-in-progress" || fail "$ed: the marker update-in-progress is left"
}
# marker FROM TO SNAPSHOT: the marker of an update in progress, as the role
# writes it.
marker() {
  hx sh -c 'printf "from: \"%s\"\nto: \"%s\"\nsnapshot: \"%s\"\ntime: \"2026-01-01T00:00:00Z\"\n" "$2" "$3" "$4" \
    >"$1/update-in-progress"' sh "$dir" "$@"
}

test_update() {
  local ed other prev cur newer db snap count key
  for ed in ts3 ts6; do
    echo "== update $ed: snapshot, restore, refused switches, rollback"
    start_host
    if [ "$ed" = ts3 ]; then
      other=ts6 prev="$previous_ts3" cur=3.13.9 newer=3.13.99 db=ts3server.sqlitedb
    else
      other=ts3 prev="$previous_ts6" cur="$current_ts6" newer=6.0.0-beta99 db=tsserver.sqlitedb
    fi
    converge "$ed-up-install" -e teamspeak_edition=$ed -e teamspeak_version="$prev"
    client "$ed" "$(secret_of "$ed")" channelcreate keep-me >/dev/null || fail "$ed: channelcreate keep-me failed"

    # The role's own install that did not finish (its compose file, no
    # records yet) is run again, but not over another data directory that
    # holds a server.
    key="$(hx sha256sum "$dir/admin-privilege-key.txt")"
    hx rm "$dir/edition" "$dir/version"
    hx mkdir -p /srv/other-data
    hx cp -a "$dir/data/$db" /srv/other-data/
    refused_here "$ed-up-own-compose-other-data" "already holds" -e teamspeak_edition=$ed -e teamspeak_version="$prev" \
      -e teamspeak_data_dir=/srv/other-data
    hx rm -r /srv/other-data
    converge "$ed-up-unfinished" -e teamspeak_edition=$ed -e teamspeak_version="$prev"
    [ "$(hx cat "$dir/edition") $(hx cat "$dir/version")" = "$ed $prev" ] || fail "$ed: the rerun install wrote no records"
    [ "$(hx sha256sum "$dir/admin-privilege-key.txt")" = "$key" ] || fail "$ed: the rerun install changed the privilege key file"
    echo "   $ed: an unfinished install is run again (no new key), not over another data directory"

    # Spec case 4: the update to the default version takes a snapshot. A
    # restore stage left by a restore that stopped half way is no data: it
    # is removed and not copied into the snapshot.
    hx sh -c 'mkdir -p "$1/data/.teamspeak-restore" && echo x >"$1/data/.teamspeak-restore/x"' sh "$dir"
    converge "$ed-up-update" -e teamspeak_edition=$ed
    hx test ! -e "$dir/data/.teamspeak-restore" || fail "$ed: the update left the stale restore stage in the data"
    runs_healthy "$ed" "$cur"
    [ "$(snapshots | wc -l | tr -d ' ')" = 1 ] || { snapshots >&2; fail "$ed: not one snapshot after the update"; }
    snap="$(snapshots)"
    [[ "$snap" == [0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9]T[0-9][0-9][0-9][0-9][0-9][0-9]Z-"$prev-to-$cur" ]] \
      || fail "$ed: the snapshot is named $snap"
    [ "$(hx cat "$dir/snapshots/$snap/version")" = "$prev" ] || fail "$ed: the snapshot's version is not $prev"
    hx grep -qF -- ":$prev\"" "$dir/snapshots/$snap/compose.yaml" || fail "$ed: the snapshot's compose.yaml does not run $prev"
    [ "$(hx stat -c '%U:%G %a' "$dir/snapshots" "$dir/snapshots/$snap" | sort -u)" = "root:root 700" ] \
      || fail "$ed: the snapshot directories are not root:root 700"
    [ "$(hx stat -c '%u:%g %a' "$dir/snapshots/$snap/data")" = "$(hx stat -c '%u:%g %a' "$dir/data")" ] \
      || fail "$ed: the snapshot's data directory lacks the owner or mode of the data directory"
    [ -z "$(hx find "$dir/snapshots/$snap/data" ! -user 9987)" ] || fail "$ed: a file of the snapshot is not owned by 9987"
    hx test -s "$dir/snapshots/$snap/data/$db" || fail "$ed: the snapshot holds no $db"
    hx test ! -e "$dir/snapshots/$snap/data/.teamspeak-restore" || fail "$ed: the snapshot holds the stale restore stage"
    echo "   $ed: the update to $cur took the snapshot $snap (owners and modes kept) and kept the channel"

    refused_here "$ed-up-downgrade" "a downgrade is not possible" -e teamspeak_edition=$ed -e teamspeak_version="$prev"
    fatal_msg "$out/$ed-up-downgrade.log" | grep -qF "setting teamspeak_restore_snapshot" \
      || fail "$ed: the downgrade refusal does not point at teamspeak_restore_snapshot"

    # Spec case 5: the snapshot restored, for one run; the data it replaces
    # (a channel made after the update) is a snapshot of its own first.
    client "$ed" "$(secret_of "$ed")" channelcreate after-update >/dev/null || fail "$ed: channelcreate after-update failed"
    once "$ed-up-restore" -e teamspeak_edition=$ed -e teamspeak_restore_snapshot="$snap"
    runs_healthy "$ed" "$prev"
    ! client "$ed" "$(secret_of "$ed")" channelexists after-update || fail "$ed: the restore kept the channel made after the update"
    [ "$(snapshots | grep -cF -- "-$cur-to-$prev")" = 1 ] || { snapshots >&2; fail "$ed: the restore took no snapshot of the data it replaced"; }
    [ -z "$(hx find "$dir/snapshots" -mindepth 1 -maxdepth 1 ! -regex '.*[0-9]')" ] \
      || { hx ls -la "$dir/snapshots" >&2; fail "$ed: the restore left a directory beside the snapshots"; }
    echo "   $ed: the snapshot restored brings back $prev with the channel"
    refused_here "$ed-up-restore-again" "was restored already" -e teamspeak_edition=$ed \
      -e teamspeak_restore_snapshot="$snap"
    unchanged "$ed-up-pinned" -e teamspeak_edition=$ed -e teamspeak_version="$prev"
    echo "   $ed: the next run with $prev pinned changes nothing"
    # The data from before the restore is in its snapshot.
    once "$ed-up-restore-before" -e teamspeak_edition=$ed \
      -e teamspeak_restore_snapshot="$(snapshots | grep -F -- "-$cur-to-$prev")"
    runs_healthy "$ed" "$cur"
    client "$ed" "$(secret_of "$ed")" channelexists after-update || fail "$ed: the data from before the restore is lost"
    echo "   $ed: the snapshot taken before the restore brings back $cur with the channel made after the update"

    # Spec case 6: no edition switch, also when the record is lost.
    refused_here "$ed-up-switch" "no migration" -e teamspeak_edition=$other
    hx rm "$dir/edition"
    refused_here "$ed-up-lost-record" "$db" -e teamspeak_edition=$other
    fatal_msg "$out/$ed-up-lost-record.log" | grep -qF "there is no migration" || fail "$ed: the lost record refusal does not say no migration"
    refused_here "$ed-up-lost-record-same" "already holds" -e teamspeak_edition=$ed -e teamspeak_version="$prev"
    hx sh -c "echo $ed >$dir/edition"
    # A data directory with a server the role did not install (a volume
    # mounted for a fresh teamspeak_dir) is not installed over.
    refused_here "$ed-up-foreign-data" "already holds" -e teamspeak_edition=$ed -e teamspeak_version="$prev" \
      -e teamspeak_dir=/opt/ts-fresh -e teamspeak_data_dir="$dir/data"
    fatal_msg "$out/$ed-up-foreign-data.log" | grep -qF "set teamspeak_import_dir" || fail "$ed: the refusal does not point at teamspeak_import_dir"
    hx test ! -e /opt/ts-fresh || fail "$ed: /opt/ts-fresh was created"

    # Three more updates back and forth keep the newest two snapshots.
    for count in 1 2 3; do
      once "$ed-up-back-$count" -e teamspeak_edition=$ed \
        -e teamspeak_restore_snapshot="$(snapshots | grep -F -- "-$prev-to-$cur" | tail -n 1)"
      runs_healthy "$ed" "$prev"
      converge "$ed-up-again-$count" -e teamspeak_edition=$ed -e teamspeak_snapshots_keep=2
      runs_healthy "$ed" "$cur"
    done
    [ "$(snapshots | wc -l | tr -d ' ')" = 2 ] || { snapshots >&2; fail "$ed: not 2 snapshots with teamspeak_snapshots_keep 2"; }
    ! snapshots | grep -qxF -- "$snap" || fail "$ed: the oldest snapshot was kept"
    echo "   $ed: three more updates keep the newest two snapshots"

    # A failed update: a tag that does not exist.
    fails "$ed-up-missing-tag" "failed before anything changed" -e teamspeak_edition=$ed -e teamspeak_version="$newer"
    fatal_msg "$out/$ed-up-missing-tag.log" | grep -qF -- ":$newer: not found" \
      || fail "$ed: the failed update does not give the pull's reason"
    runs_healthy "$ed" "$cur"
    [ "$(snapshots | wc -l | tr -d ' ')" = 2 ] || fail "$ed: the failed pull left a snapshot"
    [ -z "$(hx find "$dir/snapshots" -mindepth 1 -maxdepth 1 -name '*.partial')" ] || fail "$ed: a partial snapshot is left"
    echo "   $ed: an update to a missing tag fails, $cur runs on"

    # A failed update after the snapshot: a server that does not start is
    # rolled back to the snapshot.
    hx sh -c 'mkdir -p "$1/data/.teamspeak-restore" && echo x >"$1/data/.teamspeak-restore/x"' sh "$dir"
    hx docker commit --change 'ENTRYPOINT ["/nonexistent"]' teamspeak-teamspeak-1 "localhost/teamspeak-broken:$newer" >/dev/null
    fails "$ed-up-rollback" "and was rolled back: TeamSpeak $cur runs again, healthy" -e teamspeak_edition=$ed -e teamspeak_image=localhost/teamspeak-broken \
      -e teamspeak_version="$newer"
    runs_healthy "$ed" "$cur"
    hx test ! -e "$dir/data/.teamspeak-restore" || fail "$ed: the rollback left a restore stage in the data"
    [ "$(snapshots | wc -l | tr -d ' ')" = 3 ] || { snapshots >&2; fail "$ed: the rolled back update has no snapshot"; }
    [ -z "$(hx find "$dir/snapshots" -mindepth 1 -maxdepth 1 ! -regex '.*[0-9]')" ] \
      || { hx ls -la "$dir/snapshots" >&2; fail "$ed: the rollback left a directory beside the snapshots"; }
    unchanged "$ed-up-after-rollback" -e teamspeak_edition=$ed
    echo "   $ed: a server that does not start at $newer is rolled back to $cur"

    # An update that stopped after its snapshot: refused until it is restored.
    snap="$(snapshots | tail -n 1)"
    marker "$cur" "$newer" "$snap"
    refused_here "$ed-up-interrupted" "set teamspeak_restore_interrupted: true for one run" -e teamspeak_edition=$ed
    once "$ed-up-restore-interrupted" -e teamspeak_edition=$ed -e teamspeak_restore_interrupted=true
    runs_healthy "$ed" "$cur"
    hx test -d "$dir/snapshots/$snap.replaced" || fail "$ed: the data the interrupted update left is not kept"
    refused_here "$ed-up-nothing-interrupted" "there is no interrupted update" -e teamspeak_edition=$ed \
      -e teamspeak_restore_interrupted=true
    echo "   $ed: an interrupted update is refused, then restored with teamspeak_restore_interrupted"

    # An update that stopped during its snapshot: cleaned up, the run goes on.
    snap="20260101T000000Z-$cur-to-$newer"
    hx mkdir "$dir/snapshots/$snap.partial"
    marker "$cur" "$newer" "$snap"
    converge "$ed-up-partial" -e teamspeak_edition=$ed
    runs_healthy "$ed" "$cur"
    hx test ! -e "$dir/snapshots/$snap.partial" || fail "$ed: the partial snapshot is left"
    echo "   $ed: an update stopped during its snapshot is cleaned up"

    no_secrets
  done
}

# tree DIR: owners, modes, sizes and times of everything below DIR, which a
# refused run must leave as it is.
tree() { hx sh -c 'find "$1" -printf "%p %U:%G %m %s %T@\n" | sort' sh "$1"; }
# down DIR: the compose project in DIR stopped and its container removed.
down() { hx sh -c 'cd "$1" && docker compose down' sh "$1" >/dev/null 2>&1; }

# source_state DIR: the listing (owners, modes, sizes, times) and the sha256
# of every file below DIR.
source_state() {
  hx sh -c 'cd "$1" && find . -printf "%p %U:%G %m %s %T@\n" | sort && find . -type f -exec sha256sum {} + | sort -k2' sh "$1"
}

test_import() {
  local ed other db odb cur cid new a=/opt/ts-a b=/opt/ts-b src=/srv/ts-import before source_before
  new="ts-test-import-Wn5"
  for ed in ts3 ts6; do
    echo "== import $ed: an existing server's data, imported once"
    start_host
    if [ "$ed" = ts3 ]; then
      other=ts6 db=ts3server.sqlitedb odb=tsserver.sqlitedb cur=3.13.9
    else
      other=ts3 db=tsserver.sqlitedb odb=ts3server.sqlitedb cur="$current_ts6"
    fi

    # Installation A with a channel and a file in it (placed in the
    # channel's directory, which the server lists) and its virtual server on
    # voice port 9988, stopped, and its data copied without logs/ as a native
    # install leaves it: another owner (uid 1000), files 0600 (Review Focus
    # 4), the old names of the query lists.
    once "$ed-im-a" -e teamspeak_edition=$ed -e teamspeak_dir=$a
    cid="$(client "$ed" "$(secret_of "$ed")" channelcreate imported-chan)" || fail "$ed: channelcreate imported-chan failed"
    hx sh -c 'mkdir -p "$1/data/files/virtualserver_1/channel_$2" && echo hello >"$1/data/files/virtualserver_1/channel_$2/hello.txt"' \
      sh "$a" "$cid"
    client "$ed" "$(secret_of "$ed")" setport 9988 || fail "$ed: A's virtual server was not put on port 9988"
    down "$a"
    hx sh -c 'set -e
      cp -a "$1/data" "$2"
      rm -rf "$2/logs" "$2/query_ip_denylist.txt"
      mv "$2/query_ip_allowlist.txt" "$2/query_ip_whitelist.txt"
      echo 198.51.100.7 >>"$2/query_ip_whitelist.txt"
      echo 203.0.113.9 >"$2/query_ip_blacklist.txt"
      chown -R 1000:1000 "$2"
      find "$2" -type f -exec chmod 600 {} +' sh "$a" "$src"
    hx find "$src" -printf '%p %U:%G %m\n' >"$out/$ed-im-source.txt"
    source_before="$(source_state "$src")"

    # Spec case 7: imported into a fresh B on the same ports, with another
    # secret (set on start) and an allowlist of the role's.
    converge "$ed-im-b" -e teamspeak_edition=$ed -e teamspeak_dir=$b -e teamspeak_import_dir=$src \
      -e "$(creds "$ed" "$new")" -e '{"teamspeak_query_allowlist": ["192.0.2.10"]}'
    grep -qF "teamspeak_import_dir is ignored" "$out/$ed-im-b-again.log" \
      || { cat "$out/$ed-im-b-again.log" >&2; fail "$ed: the second run does not say that the import is done"; }
    grep -qF "The imported virtual server listened on port 9988; the role set it to 9987" "$out/$ed-im-b.log" \
      || { cat "$out/$ed-im-b.log" >&2; fail "$ed: the import does not report the voice port it set"; }
    client "$ed" "$new" login-ok || fail "$ed: the imported server does not log in with the role's secret"
    client "$ed" "$new" channelexists imported-chan || fail "$ed: the channel imported-chan was not imported"
    client "$ed" "$new" --data-dir "$b/data" fileexists "$cid" hello.txt || fail "$ed: the file hello.txt was not imported"
    [ "$(hx cat "$b/import-done")" = "$src" ] || fail "$ed: import-done does not name $src"
    [ "$(hx cat "$b/edition") $(hx cat "$b/version")" = "$ed $cur" ] || fail "$ed: the records are not $ed $cur"
    hx test ! -e "$b/import-in-progress" || fail "$ed: the marker import-in-progress is left"
    hx test ! -e "$b/admin-privilege-key.txt" || fail "$ed: a privilege key was written for the import"
    hx test -e "$b/privilege-key-written" || fail "$ed: the import does not record that no key is to be made"
    [ -z "$(hx find "$b/data" ! -user 9987 -o ! -group 9987)" ] \
      || { hx find "$b/data" -printf '%p %U:%G\n' >&2; fail "$ed: imported data not owned by 9987:9987"; }
    [ -z "$(hx find "$b/data/files" "$b/data/$db" -perm /0007)" ] || fail "$ed: imported data is readable by others"
    for line in 198.51.100.7 192.0.2.10 127.0.0.1 ::1; do
      hx grep -qxF -- "$line" "$b/data/query_ip_allowlist.txt" \
        || { hx cat "$b/data/query_ip_allowlist.txt" >&2; fail "$ed: $line is not in the imported allowlist"; }
    done
    hx grep -qxF 203.0.113.9 "$b/data/query_ip_denylist.txt" || fail "$ed: the blacklist was not imported as the denylist"
    hx test ! -e "$b/data/query_ip_whitelist.txt" -a ! -e "$b/data/query_ip_blacklist.txt" || fail "$ed: an old name was copied"
    echo "   $ed: channel, file, allowlist (old name) and denylist imported, owned by 9987, no privilege key"
    echo "   $ed: the virtual server of port 9988 is put on 9987 and healthy"
    [ "$(source_state "$src")" = "$source_before" ] || fail "$ed: the import changed its source $src"
    echo "   $ed: the import source is unchanged"

    # With the record, teamspeak_import_dir is ignored (an empty directory
    # would be refused otherwise).
    hx mkdir -p /srv/ts-other
    unchanged "$ed-im-other" -e teamspeak_edition=$ed -e teamspeak_dir=$b -e teamspeak_import_dir=/srv/ts-other \
      -e "$(creds "$ed" "$new")" -e '{"teamspeak_query_allowlist": ["192.0.2.10"]}'
    grep -qF "teamspeak_import_dir is ignored" "$out/$ed-im-other.log" || fail "$ed: the ignored import is not reported"
    [ "$(hx cat "$b/import-done")" = "$src" ] || fail "$ed: import-done changed"
    client "$ed" "$new" channelexists imported-chan || fail "$ed: the channel is gone after the ignored import"
    echo "   $ed: a second import into B is ignored, nothing changed"
    down "$b"

    # An installed server without import-done (A) is not imported into.
    before="$(tree "$a")"
    fails "$ed-im-not-empty" "is not empty" -e teamspeak_edition=$ed -e teamspeak_dir=$a -e teamspeak_import_dir=$src
    [ "$(tree "$a")" = "$before" ] || fail "$ed: the refused import changed $a"
    echo "   $ed-im-not-empty: refused, nothing changed"

    # Sources the role refuses before it creates anything.
    hx mkdir -p /srv/ts-wrong
    hx sh -c 'head -c 4096 /dev/urandom >"$1"' sh "/srv/ts-wrong/$odb"
    refused "$ed-im-other-edition" "the database of $other" -e teamspeak_edition=$ed -e teamspeak_import_dir=/srv/ts-wrong
    fatal_msg "$out/$ed-im-other-edition.log" | grep -qF "there is no migration" || fail "$ed: the refusal does not say no migration"
    refused "$ed-im-missing" "is not a directory" -e teamspeak_edition=$ed -e teamspeak_import_dir=/srv/nothing-here
    refused "$ed-im-no-db" "holds no $db" -e teamspeak_edition=$ed -e teamspeak_import_dir=/srv/ts-other
    refused "$ed-im-inside" "must lie outside" -e teamspeak_edition=$ed -e teamspeak_import_dir=$dir/data/old
    hx cp -a "$src" /srv/ts-link
    hx ln -s /etc /srv/ts-link/files/escape
    refused "$ed-im-symlink" "symbolic links" -e teamspeak_edition=$ed -e teamspeak_import_dir=/srv/ts-link
    hx cp -a "$src" /srv/ts-lic
    hx sh -c 'echo another license >/srv/ts-lic/licensekey.dat'
    refused "$ed-im-license" "differs from teamspeak_license_file" -e teamspeak_edition=$ed -e teamspeak_import_dir=/srv/ts-lic \
      -e "teamspeak_license_file=$here/fixtures/licensekey.dat"

    # A corrupt database: the import fails, the server is stopped, nothing is
    # deleted, the marker stays and every later run refuses.
    hx cp -a "$src" /srv/ts-corrupt
    hx sh -c 'rm -f "$1-wal" "$1-shm"; head -c 4096 /dev/urandom >"$1"' sh "/srv/ts-corrupt/$db"
    fails "$ed-im-corrupt" "The import of /srv/ts-corrupt" -e teamspeak_edition=$ed -e teamspeak_import_dir=/srv/ts-corrupt \
      -e teamspeak_health_timeout=30
    fatal_msg "$out/$ed-im-corrupt.log" | grep -qF "did not answer the query within 30 seconds" \
      || fail "$ed: the failed import does not say that the server did not answer"
    hx grep -qF /srv/ts-corrupt "$dir/import-in-progress" || fail "$ed: the marker of the failed import does not name its source"
    [ "$(hx docker inspect -f '{{.State.Running}}' teamspeak-teamspeak-1)" = false ] || fail "$ed: the failed import left the server running"
    hx test -s "$dir/data/$db" || fail "$ed: the failed import deleted the database"
    before="$(tree "$dir")"
    fails "$ed-im-corrupt-again" "did not complete" -e teamspeak_edition=$ed -e teamspeak_import_dir=/srv/ts-corrupt
    fatal_msg "$out/$ed-im-corrupt-again.log" | grep -qF "remove $dir and the data directory $dir/data" \
      || fail "$ed: the refusal does not say what to remove"
    fatal_msg "$out/$ed-im-corrupt-again.log" | grep -qF "the import of /srv/ts-corrupt into" \
      || fail "$ed: the refusal does not name the source of the failed import"
    fails "$ed-im-corrupt-no-import" "did not complete" -e teamspeak_edition=$ed
    [ "$(tree "$dir")" = "$before" ] || fail "$ed: a run after the failed import changed $dir"
    [ "$(source_state "$src")" = "$source_before" ] || fail "$ed: the failed import changed the source $src"
    echo "   $ed: a failed import keeps its marker and stops the server; later runs refuse"

    no_secrets
    ! grep -rqF -- "$new" "$out" || fail "$ed: the import's secret is in a file of $out"
  done
}

# All groups by default; NOIXDEV_INFRA_TEAMSPEAK_TESTS="refusals" runs only it.
scenarios="${NOIXDEV_INFRA_TEAMSPEAK_TESTS:-refusals install reconfigure update import}"
for s in $scenarios; do
  case "$s" in
    refusals | install | reconfigure | update | import) "test_$s" ;;
    *) fail "unknown scenario group $s (refusals install reconfigure update import)" ;;
  esac
done
echo "== all teamspeak tests passed"
noix_done
