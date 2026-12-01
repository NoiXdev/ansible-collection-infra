#!/usr/bin/env bash
# CrowdSec on Traefik's access log (crowdsec_traefik) with a dual-stack Traefik
# network (traefik_network_ipv6_subnet), on a throwaway systemd Ubuntu host.
# Clients reach it from containers on an outer dual-stack network with
# documentation addresses, which no allowlist covers:
#   refusals  bad settings fail before the role changes the host.
#   ban       the Traefik network is dual stack and Traefik logs the clients'
#             real addresses, IPv4 and IPv6.
# Every successful converge is repeated and must change nothing.
#
# CROWDSEC_TRAEFIK_UBUNTU selects the release (default 24.04);
# NOIXDEV_INFRA_CROWDSEC_TRAEFIK_TESTS the scenario groups (default all of
# "refusals ban").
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
# In another /64 than the attacker.
bystander_v4="$v4.30" bystander_v6="$v6:1::30"
traefik_v6_subnet="$(sed -n 's/^traefik_network_ipv6_subnet: *//p' "$here/vars.yml")"

cleanup() {
  [ "${KEEP:-0}" = 1 ] && return
  docker rm -f -v "$host" "$attacker" "$bystander" >/dev/null 2>&1 || true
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
  docker rm -f -v "$host" "$attacker" "$bystander" >/dev/null 2>&1 || true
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
  for c in attacker bystander; do
    local name ip4 ip6
    if [ "$c" = attacker ]; then
      name="$attacker" ip4="$attacker_v4" ip6="$attacker_v6"
    else
      name="$bystander" ip4="$bystander_v4" ip6="$bystander_v6"
    fi
    docker run -d --name "$name" --network "$net" --ip "$ip4" --ip6 "$ip6" \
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

test_refusals() {
  echo "== refusals: bad settings fail before any change"
  start_host
  refused traefik-v6-prefix "traefik_network_ipv6_subnet" converge.yml /opt/traefik \
    -e traefik_network_ipv6_subnet=fd00::/129
  refused traefik-v6-ipv4 "traefik_network_ipv6_subnet" converge.yml /opt/traefik \
    -e traefik_network_ipv6_subnet=172.31.0.0/24
  # An IPv4-only network of the name, as a host built before IPv6 has it.
  hx docker network create proxy >/dev/null
  refused traefik-v6-existing "docker network rm proxy" converge.yml /opt/traefik
  [ "$(hx docker network inspect -f '{{.EnableIPv6}}' proxy)" = false ] || fail "the refusal changed the network proxy"
  hx docker network rm proxy >/dev/null
  # And the other way: a dual-stack network the settings no longer want.
  hx docker network create --ipv6 --subnet fd00:1::/64 proxy >/dev/null
  refused traefik-v6-dropped "docker network rm proxy" converge.yml /opt/traefik \
    -e traefik_network_ipv6_subnet=
  hx docker network rm proxy >/dev/null
}

test_ban() {
  echo "== ban: real client addresses reach Traefik"
  start_host
  converge ban
  [ "$(hx docker network inspect -f '{{.EnableIPv6}}' proxy)" = true ] || fail "the network proxy has no IPv6"
  hx docker network inspect -f '{{range .IPAM.Config}}{{.Subnet}} {{end}}' proxy | grep -qF "$traefik_v6_subnet" \
    || fail "the network proxy lacks the subnet $traefik_v6_subnet"
  local family code
  for family in 4 6; do
    code="$(get "$attacker" "$family")"
    [ "$code" = 200 ] || fail "IPv$family: the attacker got $code for the Portainer UI, not 200"
  done
  hx docker logs traefik-traefik-1 2>&1 | grep -q "^$attacker_v4 - " \
    || fail "Traefik's access log does not show the attacker's IPv4 address $attacker_v4"
  hx docker logs traefik-traefik-1 2>&1 | grep -q "^$attacker_v6 - " \
    || { hx docker logs traefik-traefik-1 2>&1 | tail -n 5 >&2; fail "Traefik's access log does not show the attacker's IPv6 address $attacker_v6"; }
  echo "   Traefik logs $attacker_v4 and $attacker_v6"
}

# All groups by default; NOIXDEV_INFRA_CROWDSEC_TRAEFIK_TESTS="ban" runs only it.
scenarios="${NOIXDEV_INFRA_CROWDSEC_TRAEFIK_TESTS:-refusals ban}"
for s in $scenarios; do
  case "$s" in
    refusals | ban) "test_$s" ;;
    *) fail "unknown scenario group $s (refusals ban)" ;;
  esac
done
echo "== all crowdsec_traefik tests passed on ubuntu $ubuntu"
noix_done
