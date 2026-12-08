#!/usr/bin/env bash
# End-to-end test of the container roles inside a throwaway Docker-in-Docker
# host: converge twice (the second run must change nothing), then verify.
set -euo pipefail

here="$(cd "$(dirname "$0")" && pwd)"
root="$(dirname "$here")"
host="${NOIXDEV_INFRA_TEST_HOST:-noixdev-infra-test}"
out="$here/output"

cleanup() { [ "${KEEP:-0}" = 1 ] || docker rm -f "$host" >/dev/null 2>&1 || true; }
# shellcheck source=/dev/null
. "$here/lib/suite.sh"
noix_exit_guard

mkdir -p "$out/ansible_collections/noixdev"
noix_link_collection "$root" "$out"
export ANSIBLE_COLLECTIONS_PATH="$out:${ANSIBLE_COLLECTIONS_PATH:-$HOME/.ansible/collections}"
export ANSIBLE_HOST_KEY_CHECKING=False

echo "== the role's redirects template and the redirect command's library agree"
ansible-playbook -i localhost, "$here/traefik_redirects/parity.yml" >"$out/redirects-parity.log" 2>&1 \
  || { cat "$out/redirects-parity.log" >&2; echo "the redirect command renders other redirects than the role" >&2; exit 1; }

docker rm -f "$host" >/dev/null 2>&1 || true
noix_cache_run=() && noix_cache_array noix_cache_run noix_cache_run_args
noix_cache_dind=() && noix_cache_array noix_cache_dind noix_cache_dind_args
docker run -d --privileged --name "$host" ${noix_cache_run[@]+"${noix_cache_run[@]}"} docker:29-dind ${noix_cache_dind[@]+"${noix_cache_dind[@]}"} >/dev/null
until docker exec "$host" docker info >/dev/null 2>&1; do sleep 1; done
docker exec "$host" apk add --no-cache python3 bind-tools curl sudo py3-yaml >/dev/null
# Users for the traefik-redirects command: redir joins its group after the converge.
docker exec "$host" sh -c 'adduser -D redir && adduser -D other' >/dev/null
# A second local address: queries to it come from outside dns_allow.
docker exec "$host" ip addr add 192.0.2.53/32 dev lo
# An /etc/hosts entry on the host must never be served by the dns role.
docker exec "$host" sh -c 'echo "203.0.113.7 leak.internal.test" >> /etc/hosts'

# A stub tailscale CLI for dns records that follow a tailnet peer: the DNS host
# itself, one peer, and two peers that share a host name (ambiguous).
docker exec -i "$host" sh -c 'cat > /etc/tailscale-stub.json' <<'JSON'
{"Self": {"HostName": "dns-host", "TailscaleIPs": ["100.64.0.1", "fd7a:115c:a1e0::1"]},
 "Peer": {
  "nodekey:a": {"HostName": "peer-a", "TailscaleIPs": ["100.64.0.10", "fd7a:115c:a1e0::a"]},
  "nodekey:b": {"HostName": "peer-dup", "TailscaleIPs": ["100.64.0.20"]},
  "nodekey:c": {"HostName": "Peer-Dup", "TailscaleIPs": ["100.64.0.21"]}
 }}
JSON
docker exec -i "$host" sh -c 'cat > /usr/local/bin/tailscale && chmod +x /usr/local/bin/tailscale' <<'SH'
#!/bin/sh
[ "$1 $2" = "status --json" ] && exec cat /etc/tailscale-stub.json
exit 1
SH

play() { ansible-playbook -i "$here/inventory.yml" -e "test_host=$host" "$@"; }

echo "== converge"
play "$here/converge.yml" 2>&1 | tee "$out/converge.log"
grep -Eq 'WARNING.*peer-missing' "$out/converge.log" \
  || { echo "no warning for the dns record of a peer that is not on the tailnet" >&2; exit 1; }

echo "== idempotence"
play "$here/converge.yml" | tee "$out/idempotence.log"
grep -Eq 'changed=0 +unreachable=0 +failed=0' "$out/idempotence.log" \
  || { echo "second converge changed something" >&2; exit 1; }

echo "== verify"
play "$here/verify.yml"

echo "== portainer route without middlewares"
play "$here/converge.yml" -e '{"portainer_traefik_middlewares": []}' >"$out/portainer-mw-off.log" \
  || { cat "$out/portainer-mw-off.log" >&2; exit 1; }
play "$here/verify.yml" -e test_portainer_no_middlewares=true >"$out/portainer-mw-off-verify.log" \
  || { cat "$out/portainer-mw-off-verify.log" >&2; echo "the Portainer route kept its middlewares" >&2; exit 1; }
play "$here/converge.yml" >"$out/portainer-mw-on.log" \
  || { cat "$out/portainer-mw-on.log" >&2; exit 1; }
play "$here/verify.yml" >"$out/portainer-mw-on-verify.log" \
  || { cat "$out/portainer-mw-on-verify.log" >&2; echo "the Portainer route did not get its middlewares back" >&2; exit 1; }

echo "== redirects: a hand-written custom-*.yml stays, traefik_redirects come and go"
docker exec -i "$host" sh -c 'cat > /opt/traefik/dynamic/custom-test.yml' <<'YAML'
http:
  routers:
    custom-test:
      rule: Host(`handmade.test`)
      priority: 10000
      middlewares: [custom-test]
      service: noop@internal
  middlewares:
    custom-test:
      redirectRegex:
        regex: "^.*$"
        replacement: "https://new.test/hand"
        permanent: true
YAML
handmade() {
  local _
  for _ in $(seq 30); do
    [ "$(docker exec "$host" curl -s -o /dev/null -w '%{http_code} %{redirect_url}' -H 'Host: handmade.test' http://127.0.0.1/)" \
      = "301 https://new.test/hand" ] && return 0
    sleep 1
  done
  echo "handmade.test does not answer with the hand-written redirect" >&2; return 1
}
handmade
custom_sum="$(docker exec "$host" sha256sum /opt/traefik/dynamic/custom-test.yml)"
play "$here/converge.yml" -e '{"traefik_redirects": []}' >"$out/redirects-off.log" \
  || { cat "$out/redirects-off.log" >&2; exit 1; }
play "$here/verify.yml" -e test_redirects_absent=true >"$out/redirects-off-verify.log" \
  || { cat "$out/redirects-off-verify.log" >&2; echo "the redirects stayed after an empty traefik_redirects" >&2; exit 1; }
[ "$(docker exec "$host" sha256sum /opt/traefik/dynamic/custom-test.yml)" = "$custom_sum" ] \
  || { echo "traefik changed the hand-written custom-test.yml" >&2; exit 1; }
handmade
play "$here/converge.yml" >"$out/redirects-on.log" \
  || { cat "$out/redirects-on.log" >&2; exit 1; }
play "$here/verify.yml" >"$out/redirects-on-verify.log" \
  || { cat "$out/redirects-on-verify.log" >&2; echo "the redirects did not come back" >&2; exit 1; }
[ "$(docker exec "$host" sha256sum /opt/traefik/dynamic/custom-test.yml)" = "$custom_sum" ] \
  || { echo "traefik changed the hand-written custom-test.yml" >&2; exit 1; }
docker exec "$host" rm -f /opt/traefik/dynamic/custom-test.yml

echo "== redirects for a group of users without root"
docker exec "$host" adduser redir traefik-redirects >/dev/null
member() { local who="$1"; shift; docker exec -i -u "$who" "$host" "$@"; }
expect_redirect() {
  local _
  for _ in $(seq 30); do
    [ "$(docker exec "$host" curl -s -o /dev/null -w '%{http_code} %{redirect_url}' -H "Host: $1" http://127.0.0.1/)" = "301 $2" ] && return 0
    sleep 1
  done
  echo "$1 does not answer with a redirect to $2" >&2; return 1
}
sums() { docker exec "$host" sh -c 'sha256sum /etc/traefik-redirects/redirects.yml /opt/traefik/dynamic/group-redirects.yml 2>/dev/null'; }
put() { docker exec -i "$host" sh -c "cat > $1 && chmod 644 $1"; }
put /tmp/member.yml <<'YAML'
- name: member
  from: member.test
  to: https://new.test/member
YAML
put /tmp/member2.yml <<'YAML'
- name: member
  from: member.test
  to: https://new.test/member
- name: member-two
  from: member2.test
  to: https://new.test/two
YAML
put /tmp/bad.yml <<'YAML'
- name: Bad
  from: bad.test
  to: ftp://bad.test
YAML
printf '[]\n' | put /tmp/empty.yml
# The first edit starts from the example (the editor fails without it).
member redir env EDITOR="grep -q Example:" traefik-redirects edit </dev/null | grep -qx "No changes." \
  || { echo "the first edit did not start from the example" >&2; exit 1; }
member redir traefik-redirects apply /tmp/member.yml || { echo "a member could not apply a valid list" >&2; exit 1; }
expect_redirect member.test https://new.test/member/
before="$(sums)"
if member redir traefik-redirects apply /tmp/bad.yml 2>"$out/redirects-member-bad.log"; then
  echo "a member applied an invalid list" >&2; exit 1
fi
grep -q "to must be an http(s) URL" "$out/redirects-member-bad.log" || { cat "$out/redirects-member-bad.log" >&2; exit 1; }
[ "$(sums)" = "$before" ] || { echo "an invalid list changed something" >&2; exit 1; }
rc=0; printf '# base: %064d\n[]\n' 0 | member redir sudo -n /usr/local/sbin/traefik-redirects-apply 2>/dev/null || rc=$?
[ "$rc" = 2 ] || { echo "a stale base was not refused (rc $rc)" >&2; exit 1; }
[ "$(sums)" = "$before" ] || { echo "a stale base changed something" >&2; exit 1; }
# Through sudo: the root side checks again, and runs nothing from the member's PATH.
docker exec "$host" sh -c 'mkdir -p /tmp/fakebin && printf "#!/bin/sh\ntouch /tmp/logger-ran\n" > /tmp/fakebin/logger && chmod 755 /tmp/fakebin/logger'
base="$(docker exec "$host" sha256sum /etc/traefik-redirects/redirects.yml | cut -d' ' -f1)"
rc=0; { printf '# base: %s\n' "$base"; docker exec "$host" cat /tmp/bad.yml; } \
  | member redir sudo -n /usr/local/sbin/traefik-redirects-apply >/dev/null 2>&1 || rc=$?
[ "$rc" = 1 ] || { echo "the root side did not refuse an invalid list (rc $rc)" >&2; exit 1; }
{ printf '# base: %s\n' "$base"; docker exec "$host" cat /tmp/member.yml; } \
  | member redir env PATH=/tmp/fakebin:/usr/bin:/bin sudo -n /usr/local/sbin/traefik-redirects-apply >/dev/null \
  || { echo "a member could not apply through sudo" >&2; exit 1; }
docker exec "$host" test ! -e /tmp/logger-ran || { echo "the root side ran logger from the member's PATH" >&2; exit 1; }
if member redir sudo -n /usr/local/sbin/traefik-redirects-apply --regenerate </dev/null >/dev/null 2>&1; then
  echo "sudo let a member pass arguments to the apply command" >&2; exit 1
fi
member redir sudo -n -l >"$out/redirects-sudo-l.log" 2>&1 || { cat "$out/redirects-sudo-l.log" >&2; exit 1; }
if [ "$(grep -c NOPASSWD "$out/redirects-sudo-l.log")" != 1 ] \
  || ! grep -qF '(root) NOPASSWD: /usr/local/sbin/traefik-redirects-apply ""' "$out/redirects-sudo-l.log"; then
  cat "$out/redirects-sudo-l.log" >&2; echo "the member may run more than the apply command" >&2; exit 1
fi
rc=0; member other traefik-redirects show >/dev/null 2>&1 || rc=$?
[ "$rc" = 4 ] || { echo "a user outside the group was not turned away (rc $rc)" >&2; exit 1; }
if printf '# base: %064d\n[]\n' 0 | member other sudo -n /usr/local/sbin/traefik-redirects-apply >/dev/null 2>&1; then
  echo "a user outside the group ran the apply command" >&2; exit 1
fi
member redir env EDITOR="cp /tmp/member2.yml" traefik-redirects edit </dev/null || { echo "edit did not apply" >&2; exit 1; }
expect_redirect member2.test https://new.test/two/
member redir env EDITOR=true traefik-redirects edit </dev/null | grep -qx "No changes." \
  || { echo "an unchanged edit was not reported as such" >&2; exit 1; }
before="$(sums)"
play "$here/converge.yml" >"$out/redirects-group-converge.log" 2>&1 || { cat "$out/redirects-group-converge.log" >&2; exit 1; }
grep -Eq 'changed=0 +unreachable=0 +failed=0' "$out/redirects-group-converge.log" \
  || { echo "a converge changed something after a member's apply" >&2; exit 1; }
[ "$(sums)" = "$before" ] || { echo "a converge changed the members' redirects" >&2; exit 1; }
# A stored list that today's checks refuse (written before the priority cap):
# the converge warns and keeps the live file.
docker exec "$host" sh -c 'cat /tmp/member2.yml > /etc/traefik-redirects/redirects.yml && printf "  priority: 2000000\n" >> /etc/traefik-redirects/redirects.yml'
live="$(docker exec "$host" sha256sum /opt/traefik/dynamic/group-redirects.yml)"
play "$here/converge.yml" >"$out/redirects-group-invalid.log" 2>&1 || { cat "$out/redirects-group-invalid.log" >&2; echo "an invalid members' list failed the converge" >&2; exit 1; }
grep -Eq 'WARNING.*member-two' "$out/redirects-group-invalid.log" || { cat "$out/redirects-group-invalid.log" >&2; echo "no warning for the invalid members' list" >&2; exit 1; }
[ "$(docker exec "$host" sha256sum /opt/traefik/dynamic/group-redirects.yml)" = "$live" ] || { echo "the converge replaced the live file of an invalid list" >&2; exit 1; }
member redir traefik-redirects apply /tmp/empty.yml || { echo "a member could not apply an empty list" >&2; exit 1; }
docker exec "$host" test ! -e /opt/traefik/dynamic/group-redirects.yml || { echo "an empty list left group-redirects.yml" >&2; exit 1; }
member redir traefik-redirects apply /tmp/member.yml || exit 1
play "$here/converge.yml" -e '{"traefik_redirects_group": ""}' >"$out/redirects-group-off.log" 2>&1 \
  || { cat "$out/redirects-group-off.log" >&2; exit 1; }
for f in /etc/sudoers.d/traefik-redirects /usr/local/sbin/traefik-redirects-apply /usr/local/bin/traefik-redirects /usr/local/lib/traefik-redirects; do
  docker exec "$host" test ! -e "$f" || { echo "turning the group off left $f" >&2; exit 1; }
done
docker exec "$host" test -s /opt/traefik/dynamic/group-redirects.yml || { echo "turning the group off removed the members' redirects" >&2; exit 1; }
expect_redirect member.test https://new.test/member/
play "$here/converge.yml" >"$out/redirects-group-on.log" 2>&1 || { cat "$out/redirects-group-on.log" >&2; exit 1; }
member redir traefik-redirects apply /tmp/empty.yml || exit 1

echo "== portainer second server on the same host"
play "$here/portainer_second.yml" >"$out/portainer-second.log" 2>&1 \
  || { cat "$out/portainer-second.log" >&2; echo "a second Portainer server next to the first failed" >&2; exit 1; }
play "$here/portainer_second.yml" >"$out/portainer-second-again.log" 2>&1 \
  || { cat "$out/portainer-second-again.log" >&2; exit 1; }
grep -Eq 'changed=0 +unreachable=0 +failed=0' "$out/portainer-second-again.log" \
  || { cat "$out/portainer-second-again.log" >&2; echo "the second run of the second server changed something" >&2; exit 1; }
docker exec "$host" sh -c 'cd /opt/portainer-b && docker compose down -v && cd / && rm -rf /opt/portainer-b' \
  >"$out/portainer-second-down.log" 2>&1 \
  || { cat "$out/portainer-second-down.log" >&2; echo "removing the second server failed" >&2; exit 1; }

echo "== idempotence once the workers have enrolled"
play "$here/converge.yml" | tee "$out/idempotence-enrolled.log"
grep -Eq 'changed=0 +unreachable=0 +failed=0' "$out/idempotence-enrolled.log" \
  || { echo "converge changed something after the workers enrolled" >&2; exit 1; }

echo "== a changed Pulsix service still reports changed"
play "$here/converge.yml" -e '{"pulsix_manager_extra_env": {"NOIX_TEST": "1"}}' >"$out/pulsix-recreate.log"
awk '/^TASK \[/ { task = $0 } /^changed:/ && task ~ /noixdev\.infra\.pulsix_manager : Start Pulsix/ { print task }' "$out/pulsix-recreate.log" >"$out/pulsix-recreate-changed.log"
[ -s "$out/pulsix-recreate-changed.log" ] \
  || { echo "a recreated Pulsix service was not reported as changed" >&2; exit 1; }
play "$here/converge.yml" >"$out/pulsix-restored.log"

echo "== roles without Docker must fail in their Docker check"
play "$here/docker_missing.yml" >"$out/docker-missing.log" 2>&1 \
  || { cat "$out/docker-missing.log" >&2; echo "a role did not stop in its Docker check" >&2; exit 1; }
docker exec "$host" test ! -e /opt/no-docker \
  || { echo "a role touched the host before checking for Docker" >&2; exit 1; }

echo "== remote worker without token must fail"
if play "$here/worker_without_token.yml" >"$out/no-token.log" 2>&1; then
  echo "pulsix_worker started a worker that has neither identity nor token" >&2
  exit 1
fi
grep -q "No enrollment token for: edge-1" "$out/no-token.log" \
  || { cat "$out/no-token.log" >&2; exit 1; }

echo "== invalid error pages settings must fail"
if play "$here/error_pages_invalid.yml" >"$out/error-pages-invalid.log" 2>&1; then
  echo "traefik accepted error pages on a redirect or unknown entrypoint" >&2
  exit 1
fi
grep -q "Error pages entrypoints must exist" "$out/error-pages-invalid.log" \
  || { cat "$out/error-pages-invalid.log" >&2; exit 1; }
docker exec "$host" test ! -e /opt/traefik-invalid \
  || { echo "traefik touched the host before checking its settings" >&2; exit 1; }

echo "== invalid redirect settings must fail"
# Case names and message fragments from the list shared with the command's library.
redirect_cases="$(python3 -c 'import json, sys
c = json.load(open(sys.argv[1]))
for k, v in c["invalid"].items(): print(k, v["fragment"], sep="\t")
for k in c["dynamic_files_invalid"]: print(k, "traefik_dynamic_files cannot", sep="\t")
print("group_bad", "traefik_redirects_group must be a group name", sep="\t")' "$here/traefik_redirects/cases.json")"
while IFS="$(printf '\t')" read -r case msg; do
  if play "$here/traefik_redirects_invalid.yml" -e "test_case=$case" </dev/null >"$out/traefik-redirects-$case.log" 2>&1; then
    echo "traefik accepted the redirect settings of case $case" >&2; exit 1
  fi
  grep -qF "$msg" "$out/traefik-redirects-$case.log" \
    || { cat "$out/traefik-redirects-$case.log" >&2; echo "case $case was not refused with: $msg" >&2; exit 1; }
  docker exec "$host" test ! -e /opt/traefik-redirects-invalid \
    || { echo "traefik changed the host before checking the redirect settings (case $case)" >&2; exit 1; }
done <<EOF
$redirect_cases
EOF

echo "== someone's own redirects.yml is refused and left alone"
docker exec "$host" sh -c 'mkdir -p /opt/traefik-redirects-foreign/dynamic && echo "http: {}" > /opt/traefik-redirects-foreign/dynamic/redirects.yml'
foreign_sum="$(docker exec "$host" sha256sum /opt/traefik-redirects-foreign/dynamic/redirects.yml)"
if play "$here/traefik_redirects_invalid.yml" -e test_case=foreign -e test_dir=/opt/traefik-redirects-foreign \
  >"$out/traefik-redirects-foreign.log" 2>&1; then
  echo "traefik ran over someone's own redirects.yml" >&2; exit 1
fi
grep -qF "rename it to custom-" "$out/traefik-redirects-foreign.log" \
  || { cat "$out/traefik-redirects-foreign.log" >&2; echo "the foreign redirects.yml was not refused" >&2; exit 1; }
[ "$(docker exec "$host" sha256sum /opt/traefik-redirects-foreign/dynamic/redirects.yml)" = "$foreign_sum" ] \
  || { echo "traefik changed someone's own redirects.yml" >&2; exit 1; }
docker exec "$host" rm -rf /opt/traefik-redirects-foreign

echo "== traefik certificate resolvers: HTTP-01 next to DNS-01"
play "$here/traefik_acme.yml" >"$out/traefik-acme.log" 2>&1 \
  || { cat "$out/traefik-acme.log" >&2; echo "the certificate resolvers of the traefik role are wrong" >&2; exit 1; }

echo "== portainer agent registration without a token must fail"
if play "$here/portainer_register_invalid.yml" >"$out/portainer-register-invalid.log" 2>&1; then
  echo "portainer registered an agent without a token" >&2; exit 1
fi
grep -q "portainer_agent_register_api_token is empty" "$out/portainer-register-invalid.log" \
  || { cat "$out/portainer-register-invalid.log" >&2; exit 1; }
docker exec "$host" test ! -e /opt/portainer-register-invalid \
  || { echo "portainer changed the host before checking the registration settings" >&2; exit 1; }

echo "== portainer agent registration refuses a URL with unencoded reserved characters"
# A / or ? in the password ends the user info early; the URL must not reach any message.
for url in 'http://deploy:S3cretHead/tail@portainer.invalid' 'http://deploy:12345/S3cretTail@portainer.invalid'; do
  if play "$here/portainer_register_invalid.yml" -v -e "test_register_url=$url" >"$out/portainer-register-reserved.log" 2>&1; then
    echo "portainer accepted $url" >&2; exit 1
  fi
  grep -qF "Percent-encode reserved characters" "$out/portainer-register-reserved.log" \
    || { cat "$out/portainer-register-reserved.log" >&2; echo "the URL was not refused by the settings check" >&2; exit 1; }
  ! grep -qF -e "S3cret" -e "tail@" "$out/portainer-register-reserved.log" \
    || { echo "the password of the URL shows up in the output" >&2; exit 1; }
  docker exec "$host" test ! -e /opt/portainer-register-invalid \
    || { echo "portainer changed the host before checking the registration settings" >&2; exit 1; }
done

echo "== portainer refuses invalid route middlewares"
for case in agent nohost comma space newline empty dict emptydict nested null quote string; do
  if play "$here/portainer_middlewares_invalid.yml" -e "test_case=$case" >"$out/portainer-mw-$case.log" 2>&1; then
    echo "portainer accepted the route middlewares of case $case" >&2; exit 1
  fi
  grep -qF "must be a middleware name" "$out/portainer-mw-$case.log" \
    || { cat "$out/portainer-mw-$case.log" >&2; echo "case $case was not refused for its middlewares" >&2; exit 1; }
  docker exec "$host" test ! -e /opt/portainer-mw-invalid \
    || { echo "portainer changed the host before checking the route middlewares (case $case)" >&2; exit 1; }
done

echo "== portainer refuses invalid instance settings"
for case in name_dot name_at name_empty name_space socket_agent socket_misread; do
  case "$case" in
    name_*) msg="must be a Traefik name" ;;
    socket_agent) msg="an agent needs the Docker socket" ;;
    socket_misread) msg="portainer_docker_socket must be true or false" ;;
  esac
  if play "$here/portainer_instances_invalid.yml" -e "test_case=$case" >"$out/portainer-inst-$case.log" 2>&1; then
    echo "portainer accepted the instance settings of case $case" >&2; exit 1
  fi
  grep -qF "$msg" "$out/portainer-inst-$case.log" \
    || { cat "$out/portainer-inst-$case.log" >&2; echo "case $case was not refused with: $msg" >&2; exit 1; }
  docker exec "$host" test ! -e /opt/portainer-inst-invalid \
    || { echo "portainer changed the host before checking the instance settings (case $case)" >&2; exit 1; }
done

echo "== portainer agent registers itself"
play "$here/portainer_agent.yml" >"$out/portainer-agent.log" 2>&1 \
  || { cat "$out/portainer-agent.log" >&2; echo "portainer agent registration failed" >&2; exit 1; }
grep -Eq 'changed=[1-9]' "$out/portainer-agent.log" || { echo "the first registration reported no change" >&2; exit 1; }
play "$here/portainer_agent.yml" -e test_register_verify=true -v --diff >"$out/portainer-agent-again.log" 2>&1 \
  || { cat "$out/portainer-agent-again.log" >&2; exit 1; }
grep -Eq 'changed=0 +unreachable=0 +failed=0' "$out/portainer-agent-again.log" \
  || { echo "a second registration changed something" >&2; exit 1; }
token="$(docker exec "$host" cat /tmp/portainer-register-token)"

echo "== portainer agent registration in check mode creates nothing"
play "$here/portainer_agent.yml" --check -e test_register_name=check-agent >"$out/portainer-agent-check.log" 2>&1 \
  || { cat "$out/portainer-agent-check.log" >&2; echo "check mode failed" >&2; exit 1; }
play "$here/portainer_agent.yml" -e test_register_absent=check-agent >"$out/portainer-agent-absent.log" 2>&1 \
  || { cat "$out/portainer-agent-absent.log" >&2; echo "check mode created an environment" >&2; exit 1; }

echo "== a failed registration hides the credentials of the URL"
if play "$here/portainer_agent.yml" -v -e 'test_register_url=http://user:test-url-p@ssword@portainer.test:1' >"$out/portainer-agent-credentials.log" 2>&1; then
  echo "portainer registered against a port nothing listens on" >&2; exit 1
fi
grep -qF "http://portainer.test:1/api/endpoints" "$out/portainer-agent-credentials.log" \
  || { cat "$out/portainer-agent-credentials.log" >&2; echo "the error does not name the server" >&2; exit 1; }
! grep -qF -e "test-url-p" -e "ssword@" "$out/portainer-agent-credentials.log" \
  || { echo "the credentials of the URL show up in the output" >&2; exit 1; }

echo "== a failed registration masks the token in the answer of the server"
# Answers every request with 500 and the received X-API-Key as the body.
docker exec -d "$host" python3 -c '
import http.server
class H(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        body = self.headers.get("X-API-Key", "").encode()
        self.send_response(500)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)
    def log_message(self, *args):
        pass
http.server.HTTPServer(("127.0.0.1", 18099), H).serve_forever()
'
for _ in $(seq 1 30); do
  docker exec "$host" curl -s -o /dev/null http://127.0.0.1:18099 && break
  sleep 1
done
docker exec "$host" curl -s -o /dev/null http://127.0.0.1:18099 \
  || { docker exec "$host" pkill -f 18099 || true; echo "the echo server did not come up" >&2; exit 1; }
if play "$here/portainer_agent.yml" -e test_register_url=http://127.0.0.1:18099 >"$out/portainer-agent-echo.log" 2>&1; then
  docker exec "$host" pkill -f 18099 || true
  echo "portainer registered against a server that answers 500" >&2; exit 1
fi
docker exec "$host" pkill -f 18099 || true
# Not a bare '********': the banners of Ansible are full of asterisks.
grep -Eq 'curl rc [0-9]+\): .*\*{8}' "$out/portainer-agent-echo.log" \
  || { cat "$out/portainer-agent-echo.log" >&2; echo "the answer of the server is not masked" >&2; exit 1; }
! grep -qF "$token" "$out/portainer-agent-echo.log" \
  || { echo "the API token shows up in the output of the echo test" >&2; exit 1; }

echo "== portainer agent registration refuses a name with another URL"
if play "$here/portainer_agent.yml" -e test_register_endpoint=tcp://192.0.2.10:9001 >"$out/portainer-agent-conflict.log" 2>&1; then
  echo "portainer accepted an environment name that points elsewhere" >&2; exit 1
fi
grep -qF "tcp://192.0.2.10:9001" "$out/portainer-agent-conflict.log" \
  || { cat "$out/portainer-agent-conflict.log" >&2; exit 1; }
grep -Eq 'with the URL tcp://[0-9.]+:9001' "$out/portainer-agent-conflict.log" \
  || { cat "$out/portainer-agent-conflict.log" >&2; echo "the conflict does not name the existing URL" >&2; exit 1; }
play "$here/portainer_agent.yml" -e test_register_verify=true >"$out/portainer-agent-after-conflict.log" 2>&1 \
  || { cat "$out/portainer-agent-after-conflict.log" >&2; echo "the conflict changed the existing environment" >&2; exit 1; }
token="$(docker exec "$host" cat /tmp/portainer-register-token)"
! grep -qF "$token" "$out"/portainer-agent*.log \
  || { echo "the API token shows up in the output" >&2; exit 1; }

echo "== invalid dns settings must fail"
if play "$here/dns_invalid.yml" >"$out/dns-invalid.log" 2>&1; then
  echo "dns accepted a wildcard bind address" >&2
  exit 1
fi
grep -q "dns_bind needs specific addresses" "$out/dns-invalid.log" \
  || { cat "$out/dns-invalid.log" >&2; exit 1; }
docker exec "$host" test ! -e /opt/dns-invalid \
  || { echo "dns touched the host before checking its settings" >&2; exit 1; }

echo "== wildcard dns_allow must fail"
if play "$here/dns_invalid_allow.yml" >"$out/dns-invalid-allow.log" 2>&1; then
  echo "dns accepted 0.0.0.0/0 in dns_allow" >&2
  exit 1
fi
grep -q "dns needs a non-empty dns_allow without 0.0.0.0/0" "$out/dns-invalid-allow.log" \
  || { cat "$out/dns-invalid-allow.log" >&2; exit 1; }
docker exec "$host" test ! -e /opt/dns-invalid-allow \
  || { echo "dns touched the host before checking dns_allow" >&2; exit 1; }

echo "== dns record with addresses and tailscale_peer must fail"
if play "$here/dns_invalid_peer_both.yml" >"$out/dns-invalid-both.log" 2>&1; then
  echo "dns accepted a record with both addresses and tailscale_peer" >&2
  exit 1
fi
grep -q "exactly one of addresses or tailscale_peer" "$out/dns-invalid-both.log" \
  || { cat "$out/dns-invalid-both.log" >&2; exit 1; }
docker exec "$host" test ! -e /opt/dns-invalid-both \
  || { echo "dns touched the host before checking its records" >&2; exit 1; }

echo "== dns record for an ambiguous peer name must fail"
if play "$here/dns_invalid_peer_ambiguous.yml" >"$out/dns-invalid-ambiguous.log" 2>&1; then
  echo "dns picked one of two peers with the same host name" >&2
  exit 1
fi
grep -q "more than one tailnet peer" "$out/dns-invalid-ambiguous.log" \
  || { cat "$out/dns-invalid-ambiguous.log" >&2; exit 1; }
docker exec "$host" test ! -e /opt/dns-invalid-ambiguous \
  || { echo "dns touched the host before resolving its peers" >&2; exit 1; }

echo "== dns record for a peer without the tailscale CLI must fail"
if play "$here/dns_invalid_peer_no_tailscale.yml" >"$out/dns-invalid-no-tailscale.log" 2>&1; then
  echo "dns accepted a tailscale_peer record without the tailscale CLI" >&2
  exit 1
fi
if ! grep -q "peer-a.internal.test" "$out/dns-invalid-no-tailscale.log" \
  || ! grep -q "tailscale status --json failed" "$out/dns-invalid-no-tailscale.log"; then
  cat "$out/dns-invalid-no-tailscale.log" >&2
  exit 1
fi
docker exec "$host" test ! -e /opt/dns-invalid-no-tailscale \
  || { echo "dns touched the host before reading the tailnet" >&2; exit 1; }

# tailscale status --json says "Peer": null on a tailnet without peers and
# "TailscaleIPs": null for a node without addresses: warnings, no records for
# them, the DNS host's own record stays.
for stub in peer-null ips-null; do
  echo "== dns records of a tailnet with $stub stay green with a warning"
  case "$stub" in
    peer-null) peers='null' ;;
    *) peers='{"nodekey:a": {"HostName": "peer-a", "TailscaleIPs": null}}' ;;
  esac
  docker exec "$host" cp /etc/tailscale-stub.json /etc/tailscale-stub.json.saved
  docker exec -i "$host" sh -c 'cat > /etc/tailscale-stub.json' <<JSON
{"Self": {"HostName": "dns-host", "TailscaleIPs": ["100.64.0.1", "fd7a:115c:a1e0::1"]}, "Peer": $peers}
JSON
  play "$here/converge.yml" >"$out/dns-$stub.log" 2>&1 \
    || { cat "$out/dns-$stub.log" >&2; echo "dns failed on a tailnet with $stub" >&2; exit 1; }
  grep -Eq 'WARNING.*peer-a\.example\.test' "$out/dns-$stub.log" \
    || { cat "$out/dns-$stub.log" >&2; echo "no warning for peer-a with $stub" >&2; exit 1; }
  docker exec "$host" grep -q '^100\.64\.0\.1 self\.example\.test$' /opt/dns/config/hosts \
    || { docker exec "$host" cat /opt/dns/config/hosts >&2; echo "the DNS host's own record is missing with $stub" >&2; exit 1; }
  ! docker exec "$host" grep -q 'peer-a\.example\.test' /opt/dns/config/hosts \
    || { echo "peer-a got a record with $stub" >&2; exit 1; }
  docker exec "$host" mv /etc/tailscale-stub.json.saved /etc/tailscale-stub.json
done

# CoreDNS re-reads the records file every few seconds; its cache keeps the old
# answer for up to dns_ttl (60 s), so allow for both.
echo "== changed dns record is served"
play "$here/converge.yml" -e '{"dns_records": [{"name": "app.internal.test", "addresses": ["192.0.2.20"]}]}' >"$out/dns-changed.log"
for _ in $(seq 90); do
  answer="$(docker exec "$host" dig +short @127.0.0.1 app.internal.test A || true)"
  [ "$answer" = "192.0.2.20" ] && break
  sleep 1
done
[ "$answer" = "192.0.2.20" ] \
  || { echo "changed record not served, got: $answer" >&2; exit 1; }
play "$here/converge.yml" >"$out/dns-restored.log"
for _ in $(seq 90); do
  answer="$(docker exec "$host" dig +short @127.0.0.1 app.internal.test A || true)"
  [ "$answer" = "192.0.2.10" ] && break
  sleep 1
done
[ "$answer" = "192.0.2.10" ] \
  || { echo "restored record not served, got: $answer" >&2; exit 1; }

echo "== invalid dashy config must fail"
if play "$here/dashy_invalid.yml" >"$out/dashy-invalid.log" 2>&1; then
  echo "dashy accepted a config without sections" >&2
  exit 1
fi
grep -q "dashy_config needs a non-empty sections list" "$out/dashy-invalid.log" \
  || { cat "$out/dashy-invalid.log" >&2; exit 1; }
docker exec "$host" test ! -e /opt/dashy-invalid \
  || { echo "dashy touched the host before checking its config" >&2; exit 1; }

dashy_title() {
  docker exec "$host" wget -qO- --header 'Host: dashy.test' http://127.0.0.1/conf.yml 2>/dev/null \
    | sed -n 's/^ *title: //p' | head -1
}
dashy_started() { docker exec "$host" docker inspect -f '{{.State.StartedAt}}' dashy-dashy-1; }

echo "== changed dashy config is served without a manual restart"
before="$(dashy_started)"
play "$here/converge.yml" >"$out/dashy-unchanged.log"
[ "$(dashy_started)" = "$before" ] \
  || { echo "dashy restarted without a config change" >&2; exit 1; }
play "$here/converge.yml" -e '{"dashy_config": {"pageInfo": {"title": "Changed"}, "sections": [{"name": "Tools", "items": [{"title": "Portainer", "url": "http://portainer.test"}]}]}}' >"$out/dashy-changed.log"
for _ in $(seq 30); do
  [ "$(dashy_title)" = "Changed" ] && break
  sleep 1
done
[ "$(dashy_title)" = "Changed" ] \
  || { echo "changed dashy config not served, got: $(dashy_title)" >&2; exit 1; }
[ "$(dashy_started)" != "$before" ] \
  || { echo "dashy was not recreated after a config change" >&2; exit 1; }
play "$here/converge.yml" >"$out/dashy-restored.log"
for _ in $(seq 30); do
  [ "$(dashy_title)" = "Test" ] && break
  sleep 1
done
[ "$(dashy_title)" = "Test" ] \
  || { echo "restored dashy config not served, got: $(dashy_title)" >&2; exit 1; }
# Only the dashy tasks are held to "nothing changed" here; the whole converge
# is checked once the Pulsix workers have enrolled.
play "$here/converge.yml" >"$out/dashy-idempotence.log"
awk '/^TASK \[/ { task = $0 } /^changed:/ && task ~ /noixdev\.infra\.dashy/ { print task }' "$out/dashy-idempotence.log" >"$out/dashy-changed-tasks.log"
[ ! -s "$out/dashy-changed-tasks.log" ] \
  || { echo "dashy changed on a converge without a config change:" >&2; cat "$out/dashy-changed-tasks.log" >&2; exit 1; }
[ "$(dashy_title)" = "Test" ] || { echo "dashy lost its config" >&2; exit 1; }

echo "== turning error pages off cleans up"
play "$here/converge.yml" -e '{"traefik_error_pages_enabled": false}' >"$out/error-pages-off.log"
play "$here/error_pages_disabled.yml"

noix_done
echo "== all tests passed"
