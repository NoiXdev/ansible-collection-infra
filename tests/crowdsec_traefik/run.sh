#!/usr/bin/env bash
# CrowdSec on Traefik's access log (crowdsec_traefik) with a dual-stack Traefik
# network (traefik_network_ipv6_subnet), on a throwaway systemd Ubuntu host.
# Clients reach it from containers on an outer dual-stack network with
# documentation addresses, which no allowlist covers:
#   refusals  bad settings fail before the role changes the host (the
#             crowdsec role also on a host without Docker).
#   ipv6_auto traefik_network_ipv6_subnet: auto takes an existing network as
#             Docker made it (IPv4 only, dual stack, dual stack by the
#             daemon's default) while another project uses it: nothing
#             recreated, the same compose file as "".
#   ban       the Traefik network is dual stack and Traefik logs the clients'
#             real addresses, IPv4 and IPv6; repeated failed Portainer logins
#             get the client banned at the firewall (IPv4 per address, IPv6
#             per /64) while another client, failed POSTs to other paths and
#             clients that reach Traefik through Docker's userland proxy
#             (loopback, logged as the network's gateway) are never banned.
#             With the portainer role's login limit off, as it needs 7 logins
#             in a row.
#   login_limit  the portainer role's login limit (portainer_login_limit): one
#             client is limited while another logs in, all clients together
#             never trigger Portainer's own ban (403 for an hour), spellings
#             of the path or host do not get around it, CrowdSec still bans.
# Every successful converge is repeated and must change nothing.
#
# CROWDSEC_TRAEFIK_UBUNTU selects the release (default 24.04);
# NOIXDEV_INFRA_CROWDSEC_TRAEFIK_TESTS the scenario groups (default all of
# "refusals ipv6_auto ban login_limit").
set -euo pipefail

here="$(cd "$(dirname "$0")" && pwd)"
tests="$(dirname "$here")"
root="$(dirname "$tests")"
ubuntu="${CROWDSEC_TRAEFIK_UBUNTU:-24.04}"
host="${NOIXDEV_INFRA_CROWDSEC_TRAEFIK_TEST_HOST:-noixdev-infra-crowdsec-traefik-$ubuntu}"
out="$tests/output/crowdsec-traefik-$ubuntu"
net="$host-net"
attacker="$host-attacker"
bystander="$host-bystander"
curl_image=curlimages/curl:8.17.0

# Each release on its own outer subnets, so both can run at the same time.
case "$ubuntu" in
  24.04) v4=198.51.100 v6=2001:db8:100 ;;
  26.04) v4=203.0.113 v6=2001:db8:200 ;;
  *) echo "no test subnets for ubuntu $ubuntu" >&2; exit 1 ;;
esac
host_v4="$v4.10" host_v6="$v6::10"
attacker_v4="$v4.20" attacker_v6="$v6::20"
# A second address of the attacker, in its /64.
attacker_alt_v6="$v6::21"
# In another /64 than the attacker.
bystander_v4="$v4.30" bystander_v6="$v6:1::30"
# In a third /64, next to an allowlisted address (keep_v6).
neighbour_v4="$v4.40" neighbour_v6="$v6:2::40" keep_v6="$v6:2::99"
neighbour="$host-neighbour"
# vars.yml spells it otherwise; Docker shows this form.
traefik_v6_subnet=fd00:172:31:255::/64
admin_password="$(sed -n 's/^portainer_admin_password: *//p' "$here/vars.yml")"

cleanup() {
  [ "${KEEP:-0}" = 1 ] && return
  docker rm -f -v "$host" "$attacker" "$bystander" "$neighbour" >/dev/null 2>&1 || true
  docker network rm "$net" >/dev/null 2>&1 || true
}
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
# converge NAME [ansible args]: converge.yml, which must pass, and again, which
# must change nothing; the first run's output goes to $out/NAME.log.
converge() {
  local name="$1"
  shift
  play "$here/converge.yml" "$@" >"$out/$name.log" 2>&1 || { cat "$out/$name.log" >&2; fail "converge $name failed"; }
  play "$here/converge.yml" "$@" >"$out/$name-again.log" 2>&1 || { cat "$out/$name-again.log" >&2; fail "converge $name failed the second time"; }
  grep -Eq 'changed=0 +unreachable=0 +failed=0' "$out/$name-again.log" \
    || { cat "$out/$name-again.log" >&2; fail "converge $name changed something the second time"; }
}
# fatal_msg LOG: the message of the failure that stopped the run.
fatal_msg() { grep -E '^(fatal|failed): ' "$1" | tail -n 1 | sed -n 's/.*"msg": "//p'; }
# refused NAME MESSAGE PLAY PATH [ansible args]: PLAY fails with MESSAGE and
# PATH does not exist on the host afterwards.
refused() {
  local name="$1" message="$2" playbook="$3" path="$4"
  shift 4
  if play "$here/$playbook" "$@" >"$out/$name.log" 2>&1; then
    fail "$name: $playbook succeeded but must fail"
  fi
  fatal_msg "$out/$name.log" | grep -qF -- "$message" || { cat "$out/$name.log" >&2; fail "$name: the failure lacks: $message"; }
  hx test ! -e "$path" || fail "$name: $path was created"
  echo "   $name: refused"
}

# start_host: the outer network, a fresh systemd host on it (inner Docker on
# anonymous volumes, which "docker rm -v" removes with the host) and the two
# client containers.
start_host() {
  docker rm -f -v "$host" "$attacker" "$bystander" "$neighbour" >/dev/null 2>&1 || true
  docker network rm "$net" >/dev/null 2>&1 || true
  docker network create --ipv6 --subnet "$v4.0/24" --subnet "$v6::/56" "$net" >/dev/null
  docker build -q --build-arg "UBUNTU=$ubuntu" -t "noixdev-infra-host:$ubuntu" "$tests/host" >/dev/null
  noix_cache_run=() && noix_cache_array noix_cache_run noix_cache_run_args
  docker run -d --privileged --cgroupns=host -v /sys/fs/cgroup:/sys/fs/cgroup:rw \
    --tmpfs /run --tmpfs /run/lock -v /var/lib/docker -v /var/lib/containerd \
    --sysctl net.ipv6.conf.all.disable_ipv6=0 \
    --name "$host" ${noix_cache_run[@]+"${noix_cache_run[@]}"} "noixdev-infra-host:$ubuntu" >/dev/null
  docker network connect --ip "$host_v4" --ip6 "$host_v6" "$net" "$host"
  noix_cache_host_setup "$host"
  until (hx systemctl is-system-running 2>/dev/null || true) | grep -Eq "running|degraded"; do sleep 1; done
  # The image's policy-rc.d (exit 101) keeps package scripts from starting
  # services; servers have none.
  hx rm -f /usr/sbin/policy-rc.d
  play "$here/prepare.yml" >"$out/prepare.log" 2>&1 || { cat "$out/prepare.log" >&2; fail "prepare failed"; }
  local c
  for c in attacker bystander neighbour; do
    local name ip4 ip6
    case "$c" in
      attacker) name="$attacker" ip4="$attacker_v4" ip6="$attacker_v6" ;;
      bystander) name="$bystander" ip4="$bystander_v4" ip6="$bystander_v6" ;;
      neighbour) name="$neighbour" ip4="$neighbour_v4" ip6="$neighbour_v6" ;;
    esac
    docker run -d --name "$name" --cap-add NET_ADMIN --network "$net" --ip "$ip4" --ip6 "$ip6" \
      --entrypoint sleep "$curl_image" infinity >/dev/null
  done
}

# get CLIENT FAMILY [curl args]: the status of GET http://portainer.test/ from
# CLIENT (a container) over FAMILY (4 or 6); 000 when the request failed.
get() {
  local client="$1" family="$2" addr
  shift 2
  if [ "$family" = 6 ]; then addr="[$host_v6]"; else addr="$host_v4"; fi
  docker exec "$client" curl -s -o /dev/null -w '%{http_code}' --max-time 5 \
    --resolve "portainer.test:80:$addr" "$@" http://portainer.test/ || true
}

# login CLIENT FAMILY PASSWORD [PATH]: the status of a Portainer login (POST
# PATH, default /api/auth) as admin from CLIENT over FAMILY; CLIENT "host"
# sends it from inside the host to 127.0.0.1 or [::1], through Docker's
# userland proxy. Further arguments go to curl; the path is sent as it is.
login() {
  local client="$1" family="$2" password="$3" path="${4:-/api/auth}" addr
  shift $(($# < 4 ? $# : 4))
  local body="{\"username\":\"admin\",\"password\":\"$password\"}"
  if [ "$client" = host ]; then
    if [ "$family" = 6 ]; then addr="[::1]"; else addr=127.0.0.1; fi
    hx curl -s -o /dev/null -w '%{http_code}' --max-time 5 --resolve "portainer.test:80:$addr" \
      --path-as-is -H 'Content-Type: application/json' -d "$body" "$@" "http://portainer.test$path" || true
    return
  fi
  if [ "$family" = 6 ]; then addr="[$host_v6]"; else addr="$host_v4"; fi
  docker exec "$client" curl -s -o /dev/null -w '%{http_code}' --max-time 5 \
    --resolve "portainer.test:80:$addr" --path-as-is -H 'Content-Type: application/json' -d "$body" \
    "$@" "http://portainer.test$path" || true
}

# fail_logins NAME CLIENT FAMILY [PATH] [EXPECTED]: 7 failed logins, 1.2 s
# apart, each answered with EXPECTED (default 422); the 7th may also fail to
# connect (000), since the 6th can already ban the client. Portainer's own limiter
# allows a burst of 10 logins and then one a second, keyed on the peer, which
# behind Traefik is Traefik for every client; beyond it every login is
# answered 403 for an hour.
fail_logins() {
  local name="$1" client="$2" family="$3" path="${4:-/api/auth}" expected="${5:-422}" i code
  for i in 1 2 3 4 5 6 7; do
    code="$(login "$client" "$family" wrong-password "$path")"
    [ "$code" = "$expected" ] || { [ "$i" = 7 ] && [ "$code" = 000 ]; } \
      || fail "$name: failed login $i got $code, not $expected"
    sleep 1.2
  done
}

# decisions: one line "<scope> <value> <scenario>" per active decision.
decisions() {
  hx cscli decisions list -o json | python3 -I -c '
import json, sys
for alert in json.load(sys.stdin) or []:
    for d in alert.get("decisions") or []:
        print(d["scope"], d["value"], d["scenario"])'
}

# wait_decision SCOPE VALUE SCENARIO: a ban decision appears within 60 s.
wait_decision() {
  local i
  for i in $(seq 1 60); do
    decisions | grep -qxF "$1 $2 $3" && return 0
    sleep 1
  done
  decisions >&2 || true
  fail "no $1 decision for $2 by $3 within 60 s"
}

# wait_blocked CLIENT FAMILY: the client's requests stop getting through
# within 30 s (the bouncer pulls decisions every 10 s).
wait_blocked() {
  local i
  for i in $(seq 1 30); do
    [ "$(get "$1" "$2")" != 000 ] || return 0
    sleep 1
  done
  fail "IPv$2: $1 still gets through 30 s after its ban"
}

test_refusals() {
  echo "== refusals: bad settings fail before any change"
  # The crowdsec default never takes auto for a network (no host needed).
  local subnet want
  for subnet in auto "" fd00:1::/64; do
    case "$subnet" in
      fd00:1::/64) want='["172.31.255.0/24", "fd00:1::/64"]' ;;
      *) want='["172.31.255.0/24"]' ;;
    esac
    ansible-playbook "$here/crowdsec-networks.yml" -e "{\"traefik_network_ipv6_subnet\": \"$subnet\", \"want\": $want}" \
      >"$out/crowdsec-networks.log" 2>&1 \
      || { cat "$out/crowdsec-networks.log" >&2; fail "crowdsec_traefik_networks is wrong for traefik_network_ipv6_subnet '$subnet'"; }
  done
  echo "   crowdsec_traefik_networks: auto adds nothing, a subnet is added"
  start_host
  refused crowdsec-no-docker "crowdsec_traefik needs Docker" crowdsec.yml /etc/crowdsec
  play "$here/docker.yml" >"$out/docker.log" 2>&1 || { cat "$out/docker.log" >&2; fail "docker failed"; }
  refused crowdsec-acquisition-name "crowdsec_acquisitions" crowdsec.yml /etc/crowdsec \
    -e '{"crowdsec_acquisitions": [{"name": "traefik", "source": "journalctl", "journalctl_filter": ["_SYSTEMD_UNIT=x.service"], "labels": {"type": "syslog"}}]}'
  refused crowdsec-docker-user "crowdsec_bouncer_docker_user" crowdsec.yml /etc/crowdsec \
    -e '{"crowdsec_bouncer_docker_user": false}'
  refused crowdsec-container "crowdsec_traefik_container" crowdsec.yml /etc/crowdsec \
    -e '{"crowdsec_traefik_container": "traefik traefik"}'
  refused crowdsec-networks "crowdsec_traefik_networks" crowdsec.yml /etc/crowdsec \
    -e '{"crowdsec_traefik_networks": ["10.0.0.300/8"]}'
  local case entries
  for case in relative query quote dquote status method nostatus nopath; do
    case "$case" in
      relative) entries='[{"path": "api/auth", "status": [422]}]' ;;
      query) entries='[{"path": "/api/auth?x=1", "status": [422]}]' ;;
      quote) entries='[{"path": "/api/a'"'"'b", "status": [422]}]' ;;
      dquote) entries='[{"path": "/api/a\"b", "status": [422]}]' ;;
      status) entries='[{"path": "/api/auth", "status": [42]}]' ;;
      method) entries='[{"path": "/api/auth", "status": [422], "method": "post"}]' ;;
      nostatus) entries='[{"path": "/api/auth", "status": []}]' ;;
      nopath) entries='[{"status": [422]}]' ;;
    esac
    refused "crowdsec-login-$case" "crowdsec_http_login_failures" crowdsec.yml /etc/crowdsec \
      -e "{\"crowdsec_http_login_failures\": $entries}"
  done
  refused crowdsec-capacity "crowdsec_http_login_capacity" crowdsec.yml /etc/crowdsec \
    -e '{"crowdsec_http_login_capacity": 0}'
  for value in "1 minute" 0s; do
    refused "crowdsec-leakspeed-${value// /-}" "crowdsec_http_login_leakspeed" crowdsec.yml /etc/crowdsec \
      -e "{\"crowdsec_http_login_leakspeed\": \"$value\"}"
  done
  refused traefik-v6-prefix "traefik_network_ipv6_subnet" traefik.yml /opt/traefik \
    -e traefik_network_ipv6_subnet=fd00::/129
  refused traefik-v6-ipv4 "traefik_network_ipv6_subnet" traefik.yml /opt/traefik \
    -e traefik_network_ipv6_subnet=172.31.0.0/24
  # auto is matched exactly: another spelling is a typo, not auto.
  refused traefik-v6-auto-case "traefik_network_ipv6_subnet" traefik.yml /opt/traefik \
    -e traefik_network_ipv6_subnet=Auto
  # An IPv4-only network of the name, as a host built before IPv6 has it.
  hx docker network create proxy >/dev/null
  refused traefik-v6-existing "docker network rm proxy" traefik.yml /opt/traefik
  ! grep -qF "traefik_network_ipv6_subnet: auto" <<<"$(fatal_msg "$out/traefik-v6-existing.log")" \
    || fail "traefik-v6-existing: the refusal names auto, which only helps a dual-stack network"
  [ "$(hx docker network inspect -f '{{.EnableIPv6}}' proxy)" = false ] || fail "the refusal changed the network proxy"
  hx docker network rm proxy >/dev/null
  # And the other way: a dual-stack network the settings no longer want; the
  # refusal names auto for a Docker that makes every network dual stack.
  hx docker network create --ipv6 --subnet fd00:1::/64 proxy >/dev/null
  refused traefik-v6-dropped "docker network rm proxy" traefik.yml /opt/traefik \
    -e traefik_network_ipv6_subnet=
  grep -qF "traefik_network_ipv6_subnet: auto" <<<"$(fatal_msg "$out/traefik-v6-dropped.log")" \
    || { cat "$out/traefik-v6-dropped.log" >&2; fail "traefik-v6-dropped: the refusal does not name traefik_network_ipv6_subnet: auto"; }
  hx docker network rm proxy >/dev/null

  # Each case breaks one check only; "why" is in the assertion or error that
  # refused it.
  local settings why
  for case in total-burst total-rate client-burst client-rate zero text switch; do
    case "$case" in
      total-burst) settings='"portainer_login_total_burst": 6, "portainer_login_total_interval": 6' why='portainer_login_total_burst | int <= 5' ;;
      total-rate) settings='"portainer_login_total_burst": 4, "portainer_login_total_interval": 3' why='portainer_login_total_burst | int <= portainer_login_total_interval' ;;
      client-burst) settings='"portainer_login_client_burst": 4' why='portainer_login_client_burst | int < portainer_login_total_burst' ;;
      client-rate) settings='"portainer_login_client_interval": 15' why='< portainer_login_client_interval' ;;
      zero) settings='"portainer_login_client_burst": 0' why='portainer_login_client_burst | int >= 1' ;;
      text) settings='"portainer_login_total_interval": "5s"' why="'portainer_login_total_interval' is of type" ;;
      # The argument spec takes y for true, the bool filter for false.
      switch) settings='"portainer_login_limit": "y"' why='portainer_login_limit | string | lower in' ;;
    esac
    refused "portainer-login-$case" "portainer_login_" portainer.yml /opt/portainer -e "{$settings}"
    grep -qF -- "$why" "$out/portainer-login-$case.log" \
      || { cat "$out/portainer-login-$case.log" >&2; fail "portainer-login-$case: refused by another check than: $why"; }
  done
}

# traefik_twice NAME [ansible args]: traefik.yml, which must pass, and again,
# which must change nothing; the first run's output goes to $out/NAME.log.
traefik_twice() {
  local name="$1"
  shift
  play "$here/traefik.yml" "$@" >"$out/$name.log" 2>&1 || { cat "$out/$name.log" >&2; fail "$name: traefik.yml failed"; }
  play "$here/traefik.yml" "$@" >"$out/$name-again.log" 2>&1 || { cat "$out/$name-again.log" >&2; fail "$name: traefik.yml failed the second time"; }
  unchanged "$name-again"
}
# unchanged NAME: the run logged in $out/NAME.log changed nothing.
unchanged() {
  grep -Eq 'changed=0 +unreachable=0 +failed=0' "$out/$1.log" || { cat "$out/$1.log" >&2; fail "$1 changed something"; }
}
proxy() { hx docker network inspect -f "$1" proxy; }
# A container of another compose project on the network, which keeps Compose
# from removing it.
start_other() {
  hx docker run -d --name other-app --label com.docker.compose.project=other --network proxy \
    busybox:1.37 sleep infinity >/dev/null
}
# still_up NAME: the network is the one from before (ID), the other project's
# container is still on it and Traefik runs on it.
still_up() {
  local name="$1" id="$2"
  [ "$(proxy '{{.Id}}')" = "$id" ] || fail "$name: the network proxy was recreated"
  grep -qw other-app <<<"$(proxy '{{range .Containers}}{{.Name}} {{end}}')" \
    || fail "$name: the other project's container is no longer on the network proxy"
  grep -qw traefik-traefik-1 <<<"$(proxy '{{range .Containers}}{{.Name}} {{end}}')" \
    || fail "$name: Traefik is not on the network proxy"
  [ "$(hx docker inspect -f '{{.State.Running}}' traefik-traefik-1)" = true ] || fail "$name: Traefik is not running"
}
# reported NAME TEXT: the first run reported TEXT about the network.
reported() {
  grep -qF -- "\"msg\": \"$2\"" "$out/$1.log" || { cat "$out/$1.log" >&2; fail "$1: the run did not report: $2"; }
}
reset_proxy() {
  hx docker rm -f other-app >/dev/null 2>&1 || true
  hx docker compose --project-directory /opt/traefik -p traefik down >/dev/null 2>&1 || true
  hx docker network rm proxy >/dev/null 2>&1 || true
}
# docker_v6_vars FILE: docker_daemon_extra that makes every new bridge network
# dual stack, next to the cache's mirror settings (one variable holds both).
docker_v6_vars() {
  local cache=()
  noix_cache_array cache noix_cache_play_args
  if [ "${#cache[@]}" -eq 2 ]; then cat "${cache[1]#@}"; else echo "docker_daemon_extra:"; fi >"$1"
  echo '  default-network-opts: {bridge: {com.docker.network.enable_ipv6: "true"}}' >>"$1"
}

test_ipv6_auto() {
  echo "== ipv6_auto: traefik_network_ipv6_subnet auto takes the network as Docker made it"
  start_host
  play "$here/docker.yml" >"$out/docker.log" 2>&1 || { cat "$out/docker.log" >&2; fail "docker failed"; }
  local id

  # An IPv4-only network another project uses.
  hx docker network create --subnet 172.31.255.0/24 --ip-range 172.31.255.0/25 proxy >/dev/null
  start_other
  id="$(proxy '{{.Id}}')"
  traefik_twice traefik-v6-auto-v4 -e traefik_network_ipv6_subnet=auto
  still_up traefik-v6-auto-v4 "$id"
  [ "$(proxy '{{.EnableIPv6}}')" = false ] || fail "traefik-v6-auto-v4: the network proxy got IPv6"
  reported traefik-v6-auto-v4 "proxy: IPv4 only"
  # auto writes the compose file "" writes: switching changes nothing.
  hx cat /opt/traefik/compose.yaml >"$out/compose-auto.yaml"
  play "$here/traefik.yml" -e traefik_network_ipv6_subnet= >"$out/traefik-v6-auto-to-empty.log" 2>&1 \
    || { cat "$out/traefik-v6-auto-to-empty.log" >&2; fail "traefik-v6-auto-to-empty: traefik.yml failed"; }
  unchanged traefik-v6-auto-to-empty
  hx cat /opt/traefik/compose.yaml >"$out/compose-empty.yaml"
  cmp -s "$out/compose-auto.yaml" "$out/compose-empty.yaml" || fail "the compose files for auto and \"\" differ"
  echo "   traefik-v6-auto-v4: IPv4-only network kept, same compose file as \"\""
  reset_proxy

  # A dual-stack network with a subnet the settings do not name.
  hx docker network create --subnet 172.31.255.0/24 --ip-range 172.31.255.0/25 --ipv6 --subnet fd00:2::/64 proxy >/dev/null
  start_other
  id="$(proxy '{{.Id}}')"
  traefik_twice traefik-v6-auto-dual -e traefik_network_ipv6_subnet=auto
  still_up traefik-v6-auto-dual "$id"
  [ "$(proxy '{{range .IPAM.Config}}{{.Subnet}} {{end}}')" = "172.31.255.0/24 fd00:2::/64 " ] \
    || fail "traefik-v6-auto-dual: the subnets of the network proxy changed"
  reported traefik-v6-auto-dual "proxy: dual stack, fd00:2::/64 (from Docker)"
  echo "   traefik-v6-auto-dual: dual-stack network kept with fd00:2::/64"
  reset_proxy

  # The case auto is for: Docker makes every new network dual stack. "" lets
  # Compose create it, then refuses it, naming auto; auto then takes it as it
  # is, without touching the compose file or the network.
  docker_v6_vars "$out/docker-v6.yml"
  play "$here/docker.yml" -e "@$out/docker-v6.yml" >"$out/docker-v6.log" 2>&1 \
    || { cat "$out/docker-v6.log" >&2; fail "docker with IPv6 for every network failed"; }
  play "$here/traefik.yml" -e traefik_network_ipv6_subnet= >"$out/traefik-v6-daemon-first.log" 2>&1 \
    || { cat "$out/traefik-v6-daemon-first.log" >&2; fail "traefik-v6-daemon: the first run failed"; }
  [ "$(proxy '{{.EnableIPv6}}')" = true ] || fail "traefik-v6-daemon: Docker did not make the network proxy dual stack"
  local subnet hash
  subnet="$(proxy '{{range .IPAM.Config}}{{.Subnet}} {{end}}' | tr ' ' '\n' | grep : | head -n 1)"
  [ -n "$subnet" ] || fail "traefik-v6-daemon: the network proxy has no IPv6 subnet"
  if play "$here/traefik.yml" -e traefik_network_ipv6_subnet= >"$out/traefik-v6-daemon-empty.log" 2>&1; then
    fail "traefik-v6-daemon: the second run with \"\" took the dual-stack network"
  fi
  grep -qF "traefik_network_ipv6_subnet: auto" <<<"$(fatal_msg "$out/traefik-v6-daemon-empty.log")" \
    || { cat "$out/traefik-v6-daemon-empty.log" >&2; fail "traefik-v6-daemon: the refusal does not name traefik_network_ipv6_subnet: auto"; }
  start_other
  id="$(proxy '{{.Id}}')"
  hash="$(proxy '{{index .Labels "com.docker.compose.config-hash"}}')"
  hx cat /opt/traefik/compose.yaml >"$out/compose-daemon-empty.yaml"
  traefik_twice traefik-v6-auto-daemon -e traefik_network_ipv6_subnet=auto
  unchanged traefik-v6-auto-daemon
  still_up traefik-v6-auto-daemon "$id"
  [ "$(proxy '{{index .Labels "com.docker.compose.config-hash"}}')" = "$hash" ] \
    || fail "traefik-v6-auto-daemon: the network's compose config hash changed"
  hx cat /opt/traefik/compose.yaml | cmp -s - "$out/compose-daemon-empty.yaml" \
    || fail "traefik-v6-auto-daemon: auto changed the compose file"
  reported traefik-v6-auto-daemon "proxy: dual stack, $subnet (from Docker)"
  echo "   traefik-v6-auto-daemon: Docker's $subnet taken, nothing recreated"
}

test_ban() {
  echo "== ban: real client addresses reach Traefik"
  start_host
  converge ban -e "{\"crowdsec_allowlist\": [\"$keep_v6\"], \"portainer_login_limit\": false}"
  [ "$(hx docker network inspect -f '{{.EnableIPv6}}' proxy)" = true ] || fail "the network proxy has no IPv6"
  hx docker network inspect -f '{{range .IPAM.Config}}{{.Subnet}} {{end}}' proxy | grep -qF "$traefik_v6_subnet" \
    || fail "the network proxy lacks the subnet $traefik_v6_subnet"
  local family code
  for family in 4 6; do
    code="$(get "$attacker" "$family")"
    [ "$code" = 200 ] || fail "IPv$family: the attacker got $code for the Portainer UI, not 200"
  done
  # Here-strings, not pipes: under pipefail a "grep -q" that matches early makes
  # the writer die of SIGPIPE, and the match reads as a miss.
  grep -q "^$attacker_v4 - " <<<"$(hx docker logs traefik-traefik-1 2>&1)" \
    || fail "Traefik's access log does not show the attacker's IPv4 address $attacker_v4"
  grep -q "^$attacker_v6 - " <<<"$(hx docker logs traefik-traefik-1 2>&1)" \
    || { hx docker logs traefik-traefik-1 2>&1 | tail -n 5 >&2; fail "Traefik's access log does not show the attacker's IPv6 address $attacker_v6"; }
  echo "   Traefik logs $attacker_v4 and $attacker_v6"

  echo "== ban: CrowdSec reads Traefik and bans failed logins"
  hx test -f /etc/crowdsec/acquis.d/noixdev-traefik.yaml || fail "acquis.d/noixdev-traefik.yaml is missing"
  grep -qF '"crowdsecurity/traefik"' <<<"$(hx cscli collections list -o json)" || fail "crowdsecurity/traefik is not installed"
  local scenario
  for scenario in noixdev/http-login-bf noixdev/http-login-bf-ipv6; do
    grep -qF "\"$scenario\"" <<<"$(hx cscli scenarios list -o json)" || fail "the scenario $scenario is not loaded"
  done

  # Not counted: failed POSTs to a path that is not listed (404 is listed for
  # another path in vars.yml), failed logins that reach Traefik through
  # Docker's userland proxy (logged as the network's gateway), and failed
  # logins from a /64 that holds an allowlisted address.
  fail_logins other-path "$bystander" 4 /api/other 404
  fail_logins neighbour-v6 "$neighbour" 6
  fail_logins loopback-v4 host 4
  fail_logins loopback-v6 host 6

  local code
  fail_logins attacker-v4 "$attacker" 4
  wait_decision Ip "$attacker_v4" noixdev/http-login-bf
  wait_blocked "$attacker" 4
  echo "   IPv4: $attacker_v4 banned and blocked"
  fail_logins attacker-v6 "$attacker" 6
  wait_decision Range "$v6::/64" noixdev/http-login-bf-ipv6
  wait_blocked "$attacker" 6
  echo "   IPv6: $v6::/64 banned and blocked"

  for family in 4 6; do
    code="$(get "$bystander" "$family")"
    [ "$code" = 200 ] || fail "IPv$family: the bystander got $code for the Portainer UI after the bans"
    code="$(login "$bystander" "$family" "$admin_password")"
    [ "$code" = 200 ] || fail "IPv$family: the bystander's correct login got $code"
  done
  echo "   the bystander still logs in over IPv4 and IPv6"

  # Exactly the attacker's two decisions: none for the bystander, the
  # neighbour, the Traefik network, its gateway or loopback.
  local want got
  want="$(printf '%s\n' "Ip $attacker_v4 noixdev/http-login-bf" "Range $v6::/64 noixdev/http-login-bf-ipv6" | sort)"
  got="$(decisions | sort)"
  [ "$got" = "$want" ] || { echo "$got" >&2; fail "unexpected ban decisions (above)"; }
  echo "   no decision for the bystander, the neighbour, the Traefik network or loopback"
}

# expect_login NAME EXPECTED LOGIN-ARGS...: one login answered with EXPECTED.
expect_login() {
  local name="$1" expected="$2" code
  shift 2
  code="$(login "$@")"
  [ "$code" = "$expected" ] || fail "$name: the login got $code, not $expected"
}

test_login_limit() {
  echo "== login_limit: all clients together stay below Portainer's own limit"
  start_host
  converge login-limit
  local i code family client path

  # 18 logins at once from 6 sources, each within its own limit. Portainer
  # alone would answer the 11th with 403 and every login after it for an hour.
  # The spellings of the host and the limit's header must not split the count.
  local variant=0 burst="$out/login-burst" pids=()
  rm -rf "$burst" && mkdir -p "$burst"
  for i in 1 2 3; do
    for client in "$bystander" "$neighbour" host; do
      for family in 4 6; do
        variant=$((variant + 1))
        case $((variant % 3)) in
          0) login "$client" "$family" wrong-password /api/auth -H 'Host: PORTAINER.test' >"$burst/$variant" & ;;
          1) login "$client" "$family" wrong-password /api/auth -H 'Host: portainer.test:80' >"$burst/$variant" & ;;
          2) login "$client" "$family" wrong-password /api/auth -H "X-Portainer-Login-Limit: $variant" >"$burst/$variant" & ;;
        esac
        pids+=("$!")
      done
    done
  done
  wait "${pids[@]}"
  local through=0 limited=0
  for i in "$burst"/*; do
    code="$(cat "$i")"
    case "$code" in
      422) through=$((through + 1)) ;;
      429) limited=$((limited + 1)) ;;
      *) fail "a login of the burst got $code, not 422 or 429" ;;
    esac
  done
  # Burst 4, and one more for every 5 s the 18 logins take.
  if [ "$through" -lt 4 ] || [ "$through" -gt 6 ]; then
    fail "$through logins of the burst reached Portainer, not 4 to 6 ($limited limited)"
  fi
  echo "   $through of 18 logins reached Portainer, none got 403"
  sleep 32

  echo "== login_limit: one client is limited, another logs in"
  for i in 1 2 3; do expect_login "attacker-v4 $i" 422 "$attacker" 4 wrong-password; done
  expect_login "attacker-v4 4" 429 "$attacker" 4 wrong-password
  expect_login "attacker-v4, correct password" 429 "$attacker" 4 "$admin_password"
  expect_login bystander-v4 200 "$bystander" 4 "$admin_password"
  code="$(get "$attacker" 4)"
  [ "$code" = 200 ] || fail "the limited client got $code for the UI, not 200"
  for i in 1 2 3 4 5; do
    code="$(login "$attacker" 4 x /api/auth/logout)"
    [ "$code" != 429 ] || fail "logout is limited"
  done
  # The limited client gets no further with another spelling of the path.
  for path in /api%2Fauth /api%2fauth /%61pi/auth /api/%61uth /api/./auth /api/x/../auth /api/auth/ \
    /api/auth/oauth/validate /api%2Fauth/oauth/validate /api/auth%2Foauth%2Fvalidate \
    /api/auth/logout/../../auth /api/auth%2Flogout; do
    expect_login "attacker-v4 $path" 429 "$attacker" 4 wrong-password "$path"
  done
  for path in //api/auth /api//auth /API/auth; do
    code="$(login "$attacker" 4 wrong-password "$path")"
    case "$code" in
      200 | 403 | 422) fail "$path got $code: it reached Portainer's login past the limit" ;;
    esac
  done
  echo "   the limited client keeps the UI and logout, no spelling of the path gets past the limit"

  echo "== login_limit: an IPv6 client is limited per /64"
  docker exec -u 0 "$attacker" ip -6 addr add "$attacker_alt_v6/56" dev eth0
  sleep 25
  expect_login "attacker-v6 1" 422 "$attacker" 6 wrong-password
  expect_login "attacker-v6 2" 422 "$attacker" 6 wrong-password
  expect_login "attacker-v6 3, second address" 422 "$attacker" 6 wrong-password /api/auth --interface "$attacker_alt_v6"
  expect_login "attacker-v6 4, second address" 429 "$attacker" 6 wrong-password /api/auth --interface "$attacker_alt_v6"
  expect_login bystander-v6 200 "$bystander" 6 "$admin_password"

  echo "== login_limit: CrowdSec still bans"
  # 6 failures within a minute, as fast as the limit lets them through: 3, and
  # 3 more once Traefik has forgotten the client. The failures above may make
  # the ban come earlier (000).
  local round
  for round in 1 2; do
    sleep 32
    for i in 1 2 3; do
      code="$(login "$attacker" 4 wrong-password)"
      [ "$code" = 422 ] || [ "$code" = 000 ] || fail "attacker-v4, round $round, $i: got $code, not 422"
    done
  done
  wait_decision Ip "$attacker_v4" noixdev/http-login-bf
  wait_blocked "$attacker" 4
  [ "$(decisions)" = "Ip $attacker_v4 noixdev/http-login-bf" ] || { decisions >&2; fail "unexpected ban decisions (above)"; }
  echo "   $attacker_v4 banned, nobody else"

  echo "== login_limit: off"
  play "$here/portainer.yml" -e '{"portainer_login_limit": false}' >"$out/login-limit-off.log" 2>&1 \
    || { cat "$out/login-limit-off.log" >&2; fail "portainer without the login limit failed"; }
  ! hx grep -q 'portainer-login' /opt/portainer/compose.yaml || fail "the login router is still in the compose file"
  for i in $(seq 1 60); do
    [ "$(get "$bystander" 4)" != 200 ] || break
    sleep 1
  done
  for i in 1 2 3 4 5 6; do expect_login "no limit $i" 422 host 4 wrong-password; done
  # And the spelling the rule has to catch does reach Portainer's login.
  expect_login "no limit, /api%2Fauth" 422 host 4 wrong-password /api%2Fauth
}

# All groups by default; NOIXDEV_INFRA_CROWDSEC_TRAEFIK_TESTS="ban" runs only it.
scenarios="${NOIXDEV_INFRA_CROWDSEC_TRAEFIK_TESTS:-refusals ipv6_auto ban login_limit}"
for s in $scenarios; do
  case "$s" in
    refusals | ipv6_auto | ban | login_limit) "test_$s" ;;
    *) fail "unknown scenario group $s (refusals ipv6_auto ban login_limit)" ;;
  esac
done
echo "== all crowdsec_traefik tests passed on ubuntu $ubuntu"
noix_done
