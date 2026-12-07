#!/usr/bin/env bash
# End-to-end test of the garage role on a throwaway systemd host per Ubuntu
# release, with Docker inside (the docker role) and the traefik role in front
# (plain HTTP on 127.0.0.1: the entrypoint s3 on port 80 and admin on 8080;
# vars.yml). s3.garage.test and garage-ui.garage.test resolve to 127.0.0.1 on
# the test host; the AWS CLI runs there as the S3 client.
#   refusals  settings the role must refuse: each run fails with its message
#             and leaves no /opt/garage
#   install   install with the web interface router: files, published port,
#             layout (derived capacity, then garage_capacity), the S3 router
#             and the UI router only on its entrypoint, /metrics not readable
#             without a token; the UI router removed again; a fresh install
#             with sqlite, whose engine the role then does not switch
#   noop_down a run without changes over a stopped container fails, naming
#             the service, and starts nothing
#   objects   buckets, keys and permissions from the variables, S3 through
#             Traefik with the AWS CLI; changes made by hand on managed keys
#             reverted, unmanaged buckets and keys (a bucket a key made through
#             S3 among them) left alone; quotas removed; absent buckets and
#             keys deleted, a bucket with an object refused before any change;
#             a changed key secret refused
#   update    v2.5.0 updated to v2.6.0 with a backup of the metadata, the
#             object still readable; a downgrade and a major version refused;
#             garage_backups_keep over a second update
#   update_failed  a version that does not start is rolled back to v2.6.0
#             with buckets, keys and the object intact, then refused until
#             another version is set
# Each scenario but refusals removes its installation at the end.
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
# Key IDs and secrets of the objects scenario: app, ops and third are
# managed, manual is made by hand; app_secret_new replaces app's secret.
app_id="GK$(openssl rand -hex 12)"
ops_id="GK$(openssl rand -hex 12)"
third_id="GK$(openssl rand -hex 12)"
manual_id="GK$(openssl rand -hex 12)"
app_secret="$(openssl rand -hex 32)"
ops_secret="$(openssl rand -hex 32)"
third_secret="$(openssl rand -hex 32)"
manual_secret="$(openssl rand -hex 32)"
app_secret_new="$(openssl rand -hex 32)"
# No converge's output may hold one of these.
secrets=("$rpc_secret" "$admin_token" "$app_secret" "$ops_secret" "$third_secret" "$manual_secret" "$app_secret_new")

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

# The ID of the Garage container (stopped ones too), empty without one.
garage_cid() {
  h docker ps --all --quiet --filter label=com.docker.compose.project=garage \
    --filter label=com.docker.compose.service=garage
}
# api <call> [json]: the admin API on the test host's loopback, with the token
# from a root-only file there; prints the answer (no token), fails on an
# error status.
api() {
  if [ $# -gt 1 ]; then
    h sh -c 'curl -sS --fail-with-body -H "Authorization: Bearer $(cat /root/garage-token)" \
      -H "Content-Type: application/json" --data "$2" "http://127.0.0.1:3903/v2/$1"' _ "$1" "$2"
  else
    h sh -c 'curl -sS --fail-with-body -H "Authorization: Bearer $(cat /root/garage-token)" \
      "http://127.0.0.1:3903/v2/$1"' _ "$1"
  fi
}
# status_of <url> [curl args...]: the HTTP status of a request in the test
# host, without following redirects.
status_of() {
  h curl -s -o /dev/null -w '%{http_code}' "$@" || true
}
# Removes the installation: containers, files and data.
remove_garage() {
  if h test -e "$app_dir/compose.yaml"; then
    h docker compose --project-directory "$app_dir" down --volumes >/dev/null 2>&1 || true
  fi
  h rm -rf "$app_dir" /srv/garage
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
  printf '%s' "$admin_token" | hi sh -c 'umask 077 && cat >/root/garage-token'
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
  # Directories inside each other.
  refused "garage_meta_dir" -e garage_meta_dir=/srv/garage -e garage_data_dir=/srv/garage/data
  refused "garage_data_dir" -e garage_data_dir=/opt/garage/data
  # The messages of garage_check come through as they are.
  refused "garage_buckets entry 'Ab'" -e '{"garage_buckets": [{"name": "Ab"}]}'
  refused "garage_keys entry 'app': secret" \
    -e '{"garage_keys": [{"name": "app", "id": "GKaaaaaaaaaaaaaaaaaaaaaaaa", "secret": "x"}]}'
}

# One node with a role: prints "<zone> <capacity> <data partition total>
# <layout version>".
layout_of() {
  api GetClusterStatus | python3 -c '
import json, sys
s = json.load(sys.stdin)
assert len(s["nodes"]) == 1, s
n = s["nodes"][0]
r = n["role"] or {}
print(r.get("zone"), r.get("capacity"), n["dataPartition"]["total"], s["layoutVersion"])'
}

test_install() {
  echo "== install (ubuntu $1)"
  local ui=(-e garage_ui_hostname=garage-ui.garage.test -e '{"garage_traefik_ui_entrypoints": ["admin"]}')
  role_converge "${ui[@]}"
  role_converge_unchanged "${ui[@]}"

  [ "$(h stat -c '%U %a' "$app_dir/garage.toml")" = "root 600" ] \
    || fail "garage.toml is not root 0600: $(h stat -c '%U %a' "$app_dir/garage.toml")"
  h cat "$app_dir/compose.yaml" >"$out/compose.yaml"
  expect_no_secrets "$out/compose.yaml" "compose.yaml"
  h docker inspect "$(garage_cid)" >"$out/inspect.json"
  expect_no_secrets "$out/inspect.json" "docker inspect of the container"
  local ports
  ports="$(h docker port "$(garage_cid)")"
  [ "$ports" = "3903/tcp -> 127.0.0.1:3903" ] || fail "published ports: $ports"
  [ "$(status_of http://127.0.0.1:3903/health)" = 200 ] || fail "/health on loopback is not 200"

  local zone capacity total version
  read -r zone capacity total version <<<"$(layout_of)"
  [ "$zone" = dc1 ] || fail "layout zone: $zone"
  [ "$capacity" = "$total" ] || fail "layout capacity $capacity, data partition $total"

  role_converge "${ui[@]}" -e garage_capacity=10G
  local version_before="$version"
  read -r zone capacity total version <<<"$(layout_of)"
  [ "$capacity" = 10000000000 ] || fail "layout capacity after garage_capacity=10G: $capacity"
  [ "$version" -gt "$version_before" ] || fail "no new layout version: $version"
  role_converge_unchanged "${ui[@]}" -e garage_capacity=10G

  # Through Traefik: the S3 API answers an unsigned request with an S3 error.
  h curl -s http://s3.garage.test/ >"$out/s3.xml" || true
  grep -Eq '<Code>(AccessDenied|InvalidRequest)</Code>' "$out/s3.xml" \
    || fail "the S3 hostname answers no S3 error: $(head -c 300 "$out/s3.xml")"
  # The UI only on its entrypoint (admin, port 8080).
  [ "$(status_of http://garage-ui.garage.test:8080/)" = 302 ] || fail "the UI router does not redirect"
  h curl -s -o /dev/null -w '%{redirect_url}' http://garage-ui.garage.test:8080/ | grep -q '/ui/$' \
    || fail "the UI router does not redirect to /ui/"
  [ "$(status_of http://garage-ui.garage.test/)" = 404 ] || fail "the UI hostname answers on the S3 entrypoint"
  [ "$(status_of http://garage-ui.garage.test:8080/metrics)" != 200 ] || fail "/metrics is readable without a token"
  [ "$(status_of http://127.0.0.1:3903/metrics)" != 200 ] || fail "/metrics on loopback is readable without a token"

  # Without the UI hostname the router is gone; the role still reaches the
  # admin API on loopback.
  role_converge -e garage_capacity=10G
  [ "$(status_of http://garage-ui.garage.test:8080/)" = 404 ] || fail "the UI router is still there"
  h docker inspect "$(garage_cid)" | grep -q 'routers.garage-ui' && fail "the container still has UI router labels"
  [ "$(status_of http://127.0.0.1:3903/health)" = 200 ] || fail "/health on loopback is not 200 without the UI"
  role_converge_unchanged -e garage_capacity=10G

  # The directories of an installed node stay: Garage would start empty.
  role_converge_fails -e garage_capacity=10G -e garage_meta_dir=/srv/other/meta
  expect_in_log "garage_meta_dir"
  role_converge_fails -e garage_capacity=10G -e garage_data_dir=/srv/other/data
  expect_in_log "garage_data_dir"
  h test ! -e /srv/other || fail "a refused directory change created /srv/other"

  # A fresh install with sqlite; the engine of an installed node stays.
  remove_garage
  role_converge -e garage_db_engine=sqlite
  [ "$(status_of http://127.0.0.1:3903/health)" = 200 ] || fail "/health is not 200 with sqlite"
  role_converge_unchanged -e garage_db_engine=sqlite
  role_converge_fails
  expect_in_log "garage_db_engine"
  h grep -q 'db_engine = "sqlite"' "$app_dir/garage.toml" || fail "the refused engine change changed garage.toml"
  remove_garage
}

# objects_vars <variant>: garage_buckets and garage_keys of the objects
# scenario in a file of mode 0600; prints its path. Variants, each on top of
# the one before: base, noquota (photos without its quota), absent (logs and
# third absent), photos_absent (photos absent while it holds an object, and a
# quota on media), secret (absent with another secret for app).
objects_vars() {
  local file="$out/objects-$1.json"
  (
    umask 077
    env "VARIANT=$1" "APP_ID=$app_id" "OPS_ID=$ops_id" "THIRD_ID=$third_id" \
      "APP_SECRET=$app_secret" "OPS_SECRET=$ops_secret" "THIRD_SECRET=$third_secret" \
      "APP_SECRET_NEW=$app_secret_new" python3 -c '
import json, os
e, v = os.environ, os.environ["VARIANT"]
order = ["base", "noquota", "absent", "photos_absent", "secret"]
at = order.index(v)
photos = {"name": "photos"} if at >= 1 else {"name": "photos", "quota_size": "1G"}
if v == "photos_absent":
    photos = {"name": "photos", "state": "absent"}
logs = {"name": "logs", "state": "absent"} if at >= 2 else {"name": "logs"}
media = {"name": "media", "quota_objects": 10} if v == "photos_absent" else {"name": "media"}
app = {"name": "app", "id": e["APP_ID"], "secret": e["APP_SECRET_NEW"] if v == "secret" else e["APP_SECRET"],
       "buckets": [] if v == "photos_absent" else [{"bucket": "photos", "read": True, "write": True}]}
ops = {"name": "ops", "id": e["OPS_ID"], "secret": e["OPS_SECRET"], "create_bucket": True,
       "buckets": [] if at >= 2 else [{"bucket": "logs", "owner": True}]}
third = {"name": "third", "id": e["THIRD_ID"], "secret": e["THIRD_SECRET"]}
if at >= 2:
    third = {"name": "third", "id": e["THIRD_ID"], "state": "absent"}
print(json.dumps({"garage_buckets": [photos, logs, media], "garage_keys": [app, ops, third]}))' >"$file"
  )
  echo "$file"
}

# s3 <key id> <secret> <aws args...>: the AWS CLI in a container on the test
# host, against the S3 hostname through Traefik (path-style requests).
s3() {
  local id="$1" secret="$2"
  shift 2
  docker exec -e "AWS_ACCESS_KEY_ID=$id" -e "AWS_SECRET_ACCESS_KEY=$secret" "$host" \
    docker run --rm --network host --add-host s3.garage.test:127.0.0.1 \
    -e AWS_ACCESS_KEY_ID -e AWS_SECRET_ACCESS_KEY -e AWS_DEFAULT_REGION=garage \
    -e AWS_CONFIG_FILE=/aws/config -v /root/aws:/aws:ro \
    amazon/aws-cli --endpoint-url http://s3.garage.test "$@"
}

# api_status <call>: the HTTP status of a GET of the admin API.
api_status() {
  h sh -c 'curl -s -o /dev/null -w "%{http_code}" -H "Authorization: Bearer $(cat /root/garage-token)" \
    "http://127.0.0.1:3903/v2/$1"' _ "$1"
}

# local_bucket <key id> <alias>: the id of the bucket a key made through S3,
# which has only a local alias of that key (no global one).
local_bucket() {
  api ListBuckets | python3 -c '
import json, sys
for b in json.load(sys.stdin):
    if {"accessKeyId": sys.argv[1], "alias": sys.argv[2]} in b.get("localAliases", []):
        print(b["id"])' "$1" "$2"
}

# bucket_perms <bucket> <key id>: "read write owner" of the key on the
# bucket (a global alias, or id=<bucket id>), as true/false, or "none"
# without any.
bucket_perms() {
  local query="globalAlias=$1"
  case "$1" in id=*) query="$1" ;; esac
  api "GetBucketInfo?$query" | python3 -c '
import json, sys
info = json.load(sys.stdin)
for k in info["keys"]:
    if k["accessKeyId"] == sys.argv[1]:
        p = k["permissions"]
        print(str(p["read"]).lower(), str(p["write"]).lower(), str(p["owner"]).lower())
        break
else:
    print("none")' "$2"
}

# bucket_field <bucket> <python expression over info>: one value of
# GetBucketInfo.
bucket_field() {
  api "GetBucketInfo?globalAlias=$1" | python3 -c 'import json, sys; info = json.load(sys.stdin); print(eval(sys.argv[1]))' "$2"
}

# The AWS CLI image and its configuration on the test host.
s3_setup() {
  h docker pull -q amazon/aws-cli >/dev/null
  h sh -c 'mkdir -p /root/aws && printf "[default]\ns3 =\n    addressing_style = path\n" >/root/aws/config'
}

test_objects() {
  echo "== objects (ubuntu $1)"
  s3_setup
  local vars
  vars="$(objects_vars base)"
  role_converge -e "@$vars"
  role_converge_unchanged -e "@$vars"

  # app reads and writes photos, and nothing on logs.
  s3 "$app_id" "$app_secret" s3api put-object --bucket photos --key a.txt --body /etc/hostname >/dev/null \
    || fail "app cannot write to photos"
  s3 "$app_id" "$app_secret" s3api get-object --bucket photos --key a.txt /tmp/a.txt >/dev/null \
    || fail "app cannot read from photos"
  if s3 "$app_id" "$app_secret" s3api put-object --bucket logs --key a.txt --body /etc/hostname >/dev/null 2>&1; then
    fail "app can write to logs"
  fi
  [ "$(bucket_perms photos "$app_id")" = "true true false" ] || fail "app on photos: $(bucket_perms photos "$app_id")"
  [ "$(bucket_perms logs "$ops_id")" = "false false true" ] || fail "ops on logs: $(bucket_perms logs "$ops_id")"
  [ "$(bucket_field photos 'info["quotas"]["maxSize"]')" = 1000000000 ] || fail "the quota of photos is not 1G"

  # By hand: owner for app on photos, app renamed, a bucket and a key of
  # their own; ops makes a bucket through S3.
  local photos_id
  photos_id="$(bucket_field photos 'info["id"]')"
  api AllowBucketKey "{\"bucketId\": \"$photos_id\", \"accessKeyId\": \"$app_id\", \"permissions\": {\"owner\": true}}" >/dev/null
  api "UpdateKey?id=$app_id" '{"name": "x"}' >/dev/null
  api CreateBucket '{"globalAlias": "manual"}' >/dev/null
  api ImportKey "{\"accessKeyId\": \"$manual_id\", \"secretAccessKey\": \"$manual_secret\", \"name\": \"manual\"}" >/dev/null
  local manual_bid
  manual_bid="$(bucket_field manual 'info["id"]')"
  api AllowBucketKey "{\"bucketId\": \"$manual_bid\", \"accessKeyId\": \"$manual_id\", \"permissions\": {\"read\": true, \"write\": true}}" >/dev/null
  s3 "$ops_id" "$ops_secret" s3api create-bucket --bucket ops-own >/dev/null || fail "ops cannot create a bucket"

  role_converge -e "@$vars"
  [ "$(bucket_perms photos "$app_id")" = "true true false" ] || fail "app's owner on photos stayed: $(bucket_perms photos "$app_id")"
  api "GetKeyInfo?id=$app_id" | grep -q '"name": *"app"' || fail "app was not renamed back"
  [ "$(bucket_perms manual "$manual_id")" = "true true false" ] || fail "the manual key lost its rights on manual"
  [ "$(api_status "GetKeyInfo?id=$manual_id")" = 200 ] || fail "the manual key is gone"
  role_converge_unchanged -e "@$vars"
  local own
  own="id=$(local_bucket "$ops_id" ops-own)"
  [ "$own" != "id=" ] || fail "the bucket ops made through S3 is gone"
  [ "$(bucket_perms "$own" "$ops_id")" = "true true true" ] || fail "ops on ops-own: $(bucket_perms "$own" "$ops_id")"

  # The quota of photos removed.
  vars="$(objects_vars noquota)"
  role_converge -e "@$vars"
  [ "$(bucket_field photos 'info["quotas"]["maxSize"]')" = None ] || fail "the quota of photos is still set"
  role_converge_unchanged -e "@$vars"

  # logs (empty) and third deleted.
  vars="$(objects_vars absent)"
  role_converge -e "@$vars"
  [ "$(api_status "GetBucketInfo?globalAlias=logs")" = 404 ] || fail "logs is still there"
  [ "$(api_status "GetKeyInfo?id=$third_id")" = 404 ] || fail "third is still there"
  role_converge_unchanged -e "@$vars"

  # photos holds an object: refused, and media's new quota not applied.
  vars="$(objects_vars photos_absent)"
  role_converge_fails -e "@$vars"
  expect_in_log "'photos'"
  [ "$(api_status "GetBucketInfo?globalAlias=photos")" = 200 ] || fail "photos was deleted"
  [ "$(bucket_field media 'info["quotas"]["maxObjects"]')" = None ] || fail "the refused run set media's quota"
  [ "$(bucket_perms photos "$app_id")" = "true true false" ] || fail "the refused run changed app's rights"

  # Another secret for app's key ID: refused.
  vars="$(objects_vars secret)"
  role_converge_fails -e "@$vars"
  expect_in_log "'app'"
  s3 "$app_id" "$app_secret" s3api get-object --bucket photos --key a.txt /tmp/a.txt >/dev/null \
    || fail "app's secret changed"

  # Every scenario log and file of this run holds no secret.
  local f
  for f in "$out"/*.log; do expect_no_secrets "$f" "$f"; done
  remove_garage
}

# installed_tag: the image tag of the compose file.
installed_tag() {
  h sed -n 's/^    image: "[^"]*:\(v[0-9.]*\)"$/\1/p' "$app_dir/compose.yaml"
}
# s3_route: waits up to 30 seconds for Traefik to route the S3 hostname
# (an unsigned request gets 403 from Garage); right after a recreate the
# route can lag behind the container's health.
s3_route() {
  local i
  for i in $(seq 30); do
    [ "$(status_of http://s3.garage.test/)" = 403 ] && return 0
    sleep 1
  done
  fail "Traefik does not route s3.garage.test to Garage (try $i)"
}
# object_readable: app reads photos/a.txt.
object_readable() {
  s3_route
  s3 "$app_id" "$app_secret" s3api get-object --bucket photos --key a.txt /tmp/a.txt >/dev/null
}

test_update() {
  echo "== update (ubuntu $1)"
  s3_setup
  local vars
  vars="$(objects_vars base)"
  role_converge -e "@$vars" -e garage_version=v2.5.0
  s3 "$app_id" "$app_secret" s3api put-object --bucket photos --key a.txt --body /etc/hostname >/dev/null \
    || fail "app cannot write to photos on v2.5.0"

  role_converge -e "@$vars" -e garage_version=v2.6.0
  [ "$(installed_tag)" = v2.6.0 ] || fail "the compose file names $(installed_tag)"
  local backups
  backups="$(h sh -c "ls $app_dir/backups")"
  [ "$(echo "$backups" | wc -l)" -eq 1 ] || fail "backups after the update: $backups"
  h test -d "$app_dir/backups/$backups/meta" || fail "the backup $backups has no meta"
  [ "$(h stat -c '%U %a' "$app_dir/backups")" = "root 700" ] || fail "the backups directory is not root 0700"
  object_readable || fail "the object is not readable after the update"
  h test ! -e "$app_dir/update-in-progress" || fail "update-in-progress is left"
  h test ! -e "$app_dir/update-failed" || fail "update-failed was written"
  role_converge_unchanged -e "@$vars" -e garage_version=v2.6.0

  # A downgrade and a major version: refused, nothing changed.
  role_converge_fails -e "@$vars" -e garage_version=v2.5.0
  expect_in_log "downgrade"
  role_converge_fails -e "@$vars" -e garage_version=v3.0.0
  expect_in_log "garagehq.deuxfleurs.fr/documentation/upgrading"
  [ "$(installed_tag)" = v2.6.0 ] || fail "a refused version changed the compose file"

  # A second update keeps one backup with garage_backups_keep: 1.
  h docker tag dxflrs/garage:v2.6.0 dxflrs/garage:v2.6.1
  role_converge -e "@$vars" -e garage_version=v2.6.1 -e garage_backups_keep=1
  backups="$(h sh -c "ls $app_dir/backups")"
  [ "$(echo "$backups" | wc -l)" -eq 1 ] || fail "backups with garage_backups_keep 1: $backups"
  case "$backups" in *-v2.6.0-to-v2.6.1) ;; *) fail "the backup kept is $backups" ;; esac
  object_readable || fail "the object is not readable after the second update"
  remove_garage
}

test_update_failed() {
  echo "== update_failed (ubuntu $1)"
  s3_setup
  local vars
  vars="$(objects_vars base)"
  role_converge -e "@$vars"
  s3 "$app_id" "$app_secret" s3api put-object --bucket photos --key a.txt --body /etc/hostname >/dev/null \
    || fail "app cannot write to photos"
  # A version whose /garage exits 1.
  hi sh -c 'mkdir -p /tmp/bad && cat >/tmp/bad/Dockerfile' <<'EOF'
FROM busybox
RUN printf '#!/bin/sh\nexit 1\n' >/garage && chmod 755 /garage
ENTRYPOINT ["/garage", "server"]
EOF
  h docker build -q -t dxflrs/garage:v2.6.98 /tmp/bad >/dev/null

  role_converge_fails -e "@$vars" -e garage_version=v2.6.98 -e garage_health_timeout=20
  expect_in_log "v2.6.98"
  [ "$(installed_tag)" = v2.6.0 ] || fail "the compose file names $(installed_tag) after the rollback"
  [ "$(status_of http://127.0.0.1:3903/health)" = 200 ] || fail "v2.6.0 is not healthy after the rollback"
  object_readable || fail "the object is not readable after the rollback"
  [ "$(bucket_perms photos "$app_id")" = "true true false" ] || fail "app's rights after the rollback"
  h grep -q 'failed_version: v2.6.98' "$app_dir/update-failed" || fail "update-failed does not name v2.6.98"
  h grep -q 'rolled_back_to: v2.6.0' "$app_dir/update-failed" || fail "update-failed does not name v2.6.0"
  h test ! -e "$app_dir/update-in-progress" || fail "update-in-progress is left"

  role_converge_fails -e "@$vars" -e garage_version=v2.6.98
  expect_in_log "v2.6.98"
  [ "$(installed_tag)" = v2.6.0 ] || fail "the refused version changed the compose file"

  role_converge -e "@$vars"
  h test ! -e "$app_dir/update-failed" || fail "update-failed is left after a run with v2.6.0"
  role_converge_unchanged -e "@$vars"
  remove_garage
}

test_noop_down() {
  echo "== noop_down (ubuntu $1)"
  role_converge
  h docker stop "$(garage_cid)" >/dev/null
  role_converge_fails
  expect_in_log "service garage"
  expect_in_log "not running"
  [ "$(h docker inspect -f '{{.State.Running}}' "$(garage_cid)")" = false ] || fail "the run started Garage"
  h docker start "$(garage_cid)" >/dev/null
  role_converge_unchanged

  # Removed with docker compose down: the next run starts it again.
  h docker compose --project-directory "$app_dir" down >/dev/null 2>&1
  role_converge
  [ "$(h docker inspect -f '{{.State.Running}}' "$(garage_cid)")" = true ] || fail "Garage is not running after compose down"
  role_converge_unchanged

  # An update that stopped after its container was removed: the run names the
  # marker of the update, not the layout.
  h docker compose --project-directory "$app_dir" down >/dev/null 2>&1
  h sh -c "printf 'from: v2.5.0\nto: v2.6.0\nbackup: /opt/garage/backups/x\n' >$app_dir/update-in-progress"
  role_converge_fails
  expect_in_log "update-in-progress"
  h rm -f "$app_dir/update-in-progress"
  remove_garage

  # A first install whose start fails (the Traefik network is missing) works
  # on the next run.
  h docker network create garage-test-net >/dev/null
  role_converge_fails -e garage_traefik_network=garage-missing-net
  role_converge -e garage_traefik_network=garage-test-net
  role_converge_unchanged -e garage_traefik_network=garage-test-net
  remove_garage
  h docker network rm garage-test-net >/dev/null
}

# All scenarios by default; NOIXDEV_INFRA_GARAGE_TESTS="refusals" runs only
# these. A new scenario is a test_<name> function and one line in the case
# below.
all_scenarios="refusals install noop_down objects update update_failed"
scenarios="${NOIXDEV_INFRA_GARAGE_TESTS:-$all_scenarios}"
for ubuntu in $releases; do
  out="$tests/output/garage-$ubuntu"
  mkdir -p "$out"
  start_host "$ubuntu"
  for scenario in $scenarios; do
    case "$scenario" in
      refusals) test_refusals "$ubuntu" ;;
      install) test_install "$ubuntu" ;;
      noop_down) test_noop_down "$ubuntu" ;;
      objects) test_objects "$ubuntu" ;;
      update) test_update "$ubuntu" ;;
      update_failed) test_update_failed "$ubuntu" ;;
      *) fail "unknown scenario $scenario ($all_scenarios)" ;;
    esac
  done
  cleanup
done

noix_done
echo "== all garage tests passed"
