#!/usr/bin/env bash
# Test of the system_update role on a throwaway systemd Ubuntu host whose only
# apt source is a local repository of small test packages, so that no release
# of Ubuntu's decides what there is to upgrade:
#   refusals  a bad upgrade mode, and a hold list that is not a list of
#             package names, refused before any change
#   upgrade   a new version of a package is installed and reported, a
#             dependency nothing needs any more removed only with
#             system_update_autoremove, and a second run changes nothing
#   hold      a package held for the run stays at its version and is not held
#             afterwards, also when the upgrade fails; one the administrator
#             held stays held; one that is not installed is skipped; holds a
#             stopped run left are released by the next one
#   lock      locks of dpkg held by another process are waited for, and the
#             run fails once system_update_lock_timeout is over
#   reboot    /var/run/reboot-required: the host is rebooted (through the
#             test's stand-ins, a container cannot), Docker waited for only
#             when it ran before; with system_update_reboot false a report
#             names the packages and nothing reboots; without the file nothing
#             reboots
#   check     check mode installs, holds and reboots nothing and reports what
#             it would do
# SYSTEM_UPDATE_UBUNTU selects the release (default 24.04);
# NOIXDEV_INFRA_SYSTEM_UPDATE_TESTS selects scenarios.
# The single-quoted scripts expand inside the container, not here.
# shellcheck disable=SC2016
set -euo pipefail

here="$(cd "$(dirname "$0")" && pwd)"
tests="$(dirname "$here")"
root="$(dirname "$tests")"
ubuntu="${SYSTEM_UPDATE_UBUNTU:-24.04}"
host="${NOIXDEV_INFRA_SYSTEM_UPDATE_TEST_HOST:-noixdev-infra-system-update-$ubuntu}"
out="$tests/output/system_update-$ubuntu"
holds_file=/var/lib/noixdev-infra-system-update.holds

cleanup() { [ "${KEEP:-0}" = 1 ] || docker rm -f -v "$host" >/dev/null 2>&1 || true; }
# shellcheck source=/dev/null
. "$here/../lib/suite.sh"
noix_exit_guard

mkdir -p "$out" "$tests/output/ansible_collections/noixdev"
noix_link_collection "$root" "$tests/output"
export ANSIBLE_COLLECTIONS_PATH="$tests/output:${ANSIBLE_COLLECTIONS_PATH:-$HOME/.ansible/collections}"

fail() { echo "$*" >&2; exit 1; }
hx() { docker exec "$host" "$@"; }
play() { ansible-playbook -i "$tests/inventory.yml" -e "test_host=$host" "$here/converge.yml" "$@"; }
# run NAME [ansible args]: the role, which must pass; its output goes to
# $out/NAME.log.
run() {
  local name="$1"
  shift
  play "$@" >"$out/$name.log" 2>&1 || { cat "$out/$name.log" >&2; fail "run $name failed"; }
}
# run_fails NAME [ansible args]: the role must fail.
run_fails() {
  local name="$1"
  shift
  if play "$@" >"$out/$name.log" 2>&1; then fail "run $name passed but must fail"; fi
}
in_log() { grep -qF -- "$2" "$out/$1.log" || { cat "$out/$1.log" >&2; fail "$1.log lacks: $2"; }; }
not_in_log() { if grep -qF -- "$2" "$out/$1.log"; then fail "$1.log holds: $2"; fi; }
unchanged() { grep -Eq 'changed=0 ' "$out/$1.log" || { cat "$out/$1.log" >&2; fail "run $1 changed something"; }; }
# The installed version of a package, empty without one.
version_of() { hx dpkg-query --show '--showformat=${db:Status-Abbrev}${Version}' "$1" 2>/dev/null | sed -n 's/^.i //p'; }
expect_version() { [ "$(version_of "$1")" = "$2" ] || fail "$1 is at '$(version_of "$1")', not '$2'"; }
# Fails unless exactly these packages are held: expect_held [name...].
expect_held() {
  local held
  held="$(hx apt-mark showhold | sort | tr '\n' ' ')"
  [ "$held" = "$(printf '%s\n' "$@" | sort | tr '\n' ' ' | sed 's/^ $//')" ] || fail "held packages: '$held', not '$*'"
  hx test ! -e "$holds_file" || fail "$holds_file is left"
}
# publish NAME VERSION [control line] [postinst body]: puts the package into
# the local repository, which holds its newest version only.
publish() {
  local name="$1" version="$2" control="${3:-}" postinst="${4:-}"
  hx sh -ec '
    dir=$(mktemp -d) && mkdir "$dir/DEBIAN" /srv/repo 2>/dev/null || mkdir -p "$dir/DEBIAN" /srv/repo
    { printf "Package: %s\nVersion: %s\nArchitecture: all\nMaintainer: Test <test@example.test>\nDescription: test package\n" "$1" "$2"
      if [ -n "$3" ]; then printf "%s\n" "$3"; fi; } >"$dir/DEBIAN/control"
    if [ -n "$4" ]; then printf "#!/bin/sh\n%s\n" "$4" >"$dir/DEBIAN/postinst"; chmod 0755 "$dir/DEBIAN/postinst"; fi
    rm -f "/srv/repo/$1"_*.deb
    dpkg-deb --build --root-owner-group "$dir" "/srv/repo/$1_$2_all.deb" >/dev/null
    rm -r "$dir"
    cd /srv/repo
    for deb in *.deb; do
      dpkg-deb -f "$deb"
      printf "Filename: ./%s\nSize: %s\nSHA256: %s\n\n" "$deb" "$(stat -c %s "$deb")" "$(sha256sum "$deb" | cut -d" " -f1)"
    done >Packages' sh "$name" "$version" "$control" "$postinst"
}
install_now() { hx sh -c 'apt-get -qq update && DEBIAN_FRONTEND=noninteractive apt-get -qq install -y "$@" >/dev/null 2>&1' sh "$@"; }

docker build -q --build-arg "UBUNTU=$ubuntu" -t "noixdev-infra-host:$ubuntu" "$tests/host" >/dev/null
# A fresh host with only the local repository, and with python3-apt, which a
# server has and the apt module needs. The packages nothing needs go before
# the tests count what autoremove removes.
new_host() {
  docker rm -f -v "$host" >/dev/null 2>&1 || true
  docker run -d --privileged --cgroupns=host -v /sys/fs/cgroup:/sys/fs/cgroup:rw \
    --tmpfs /run --tmpfs /run/lock --name "$host" "noixdev-infra-host:$ubuntu" >/dev/null
  until (hx systemctl is-system-running 2>/dev/null || true) | grep -Eq "running|degraded"; do sleep 1; done
  hx sh -ec 'export DEBIAN_FRONTEND=noninteractive
    { apt-get -qq update && apt-get -qq install -y python3-apt && apt-get -qq autoremove -y; } >/dev/null 2>&1
    rm -rf /etc/apt/sources.list /etc/apt/sources.list.d/* /var/lib/apt/lists/*
    mkdir -p /srv/repo
    echo "deb [trusted=yes] file:/srv/repo ./" >/etc/apt/sources.list.d/test.list'
  publish noix-a 1
  publish noix-b 1
  publish noix-lib 1
  publish noix-app 1 "Depends: noix-lib"
  install_now noix-a noix-b noix-app
}

test_refusals() {
  echo "== bad settings must be refused before any change"
  publish noix-a 2
  local name value
  run_fails bad-upgrade -e system_update_upgrade=full
  in_log bad-upgrade "system_update_upgrade must be dist or safe"
  # A string (it would be read as its characters), a mapping, an entry that is
  # no string, and names apt would read as something else. The role's argument
  # spec refuses some of them with a message of its own.
  while IFS='|' read -r name value; do
    run_fails "bad-hold-$name" -e "{\"system_update_hold\": $value}"
    grep -Eq "system_update_hold must be a list of package names|'system_update_hold' is of type" "$out/bad-hold-$name.log" ||
      { cat "$out/bad-hold-$name.log" >&2; fail "bad-hold-$name.log names no reason"; }
    unchanged "bad-hold-$name"
  done <<'EOF'
string|"noix-a"
mapping|{"noix-a": 1}
number|[1]
null|[null]
version|["noix-a=1"]
arch|["noix-a:amd64"]
upper|["Noix-A"]
option|["--help"]
newline|["noix-a\n"]
EOF
  expect_version noix-a 1
  expect_held
}

test_upgrade() {
  echo "== a new version must be installed and reported, and a second run change nothing"
  publish noix-a 3
  run upgrade
  in_log upgrade "system_update: 1 package upgraded"
  not_in_log upgrade "rebooted"
  expect_version noix-a 3
  run upgrade-again
  in_log upgrade-again "system_update: 0 packages upgraded"
  unchanged upgrade-again

  echo "== system_update_autoremove must decide about packages nothing needs"
  publish noix-app 2
  run no-autoremove -e '{"system_update_autoremove": false}'
  expect_version noix-app 2
  expect_version noix-lib 1
  run autoremove
  in_log autoremove "system_update: 0 packages upgraded, 1 removed"
  expect_version noix-lib ""

  echo "== safe, and its other name yes"
  publish noix-a 4
  run safe -e system_update_upgrade=safe
  expect_version noix-a 4
  publish noix-a 5
  run yes -e '{"system_update_upgrade": "yes"}'
  expect_version noix-a 5
}

test_hold() {
  echo "== a package held for the run must stay and not be held afterwards"
  publish noix-a 6
  publish noix-b 6
  run hold -e '{"system_update_hold": ["noix-a", "noix-not-installed"]}'
  expect_version noix-a 5
  expect_version noix-b 6
  expect_held
  # A second run with the holds and nothing new changes nothing.
  run hold-again -e '{"system_update_hold": ["noix-a"]}'
  unchanged hold-again
  expect_held

  echo "== a package the administrator held must stay held"
  hx apt-mark hold noix-b >/dev/null
  publish noix-b 7
  run admin-hold -e '{"system_update_hold": ["noix-a", "noix-b"]}'
  expect_version noix-b 6
  expect_held noix-b
  run admin-hold-unlisted
  expect_version noix-a 6
  expect_version noix-b 6
  expect_held noix-b
  hx apt-mark unhold noix-b >/dev/null

  echo "== a failing upgrade must release the run's holds"
  publish noix-a 8
  publish noix-b 8 "" "exit 1"
  run_fails broken -e '{"system_update_hold": ["noix-a"]}'
  in_log broken "Run the upgrade"
  expect_version noix-a 6
  expect_held
  publish noix-b 9
  hx sh -c 'apt-get -qq update && DEBIAN_FRONTEND=noninteractive apt-get -qq install -y -f noix-b >/dev/null 2>&1'
  expect_version noix-b 9

  echo "== the holds a stopped run left must be released"
  hx apt-mark hold noix-a >/dev/null
  # With one that apt no longer knows, which must not block the runs.
  hx sh -c "printf 'noix-gone\nnoix-a\n' >$holds_file"
  run leftover
  expect_version noix-a 8
  expect_held
}

# lock_dpkg SECONDS: another process holds dpkg's locks for that long.
lock_dpkg() {
  docker exec -d "$host" python3 -c '
import fcntl, sys, time
files = [open("/var/lib/dpkg/" + name, "w") for name in ("lock-frontend", "lock")]
for file in files:
    fcntl.lockf(file, fcntl.LOCK_EX)
open("/run/dpkg-locked", "w").close()
time.sleep(int(sys.argv[1]))' "$1"
  until hx test -e /run/dpkg-locked; do sleep 0.5; done
  hx rm /run/dpkg-locked
}

test_lock() {
  echo "== dpkg's locks must be waited for, also with translated messages"
  publish noix-a 10
  # Stands in for a language pack: only with LC_ALL=C are the messages English.
  hx sh -ec 'cat >/usr/local/bin/apt-mark <<"EOF"
#!/bin/sh
[ "$(printenv LC_ALL)" != C ] || exec /usr/bin/apt-mark "$@"
/usr/bin/apt-mark "$@" 2>/run/apt-mark.err
rc=$?
sed "s/[Ll]ock/Sperre/g" /run/apt-mark.err >&2
exit $rc
EOF
    chmod 0755 /usr/local/bin/apt-mark'
  lock_dpkg 40
  run lock -e '{"system_update_hold": ["noix-b"]}'
  hx rm /usr/local/bin/apt-mark
  expect_version noix-a 10
  expect_held
  publish noix-a 11
  lock_dpkg 60
  run_fails lock-timeout -e system_update_lock_timeout=5
  expect_version noix-a 10
  expect_held
  hx pkill -f fcntl.lockf || true
  run lock-after
  expect_version noix-a 11
}

# The reboot's stand-ins: the command counts its calls, removes the request
# and, as a reboot does, stops Docker, which starts again 10 seconds later
# when it ran; the boot ID is a new one.
fakes=(-e system_update_reboot_command=/usr/local/bin/fake-reboot -e "system_update_boot_time_command='cat /etc/fake-boot-id'")
reboots() { hx sh -c 'cat /etc/fake-reboots 2>/dev/null || echo 0'; }
ask_reboot() { hx sh -c 'echo "*** System restart required ***" >/run/reboot-required; printf "linux-image-test\nlinux-base\nlinux-image-test\n" >/run/reboot-required.pkgs'; }
install_fakes() {
  hx sh -ec '
    echo boot-0 >/etc/fake-boot-id
    cat >/usr/local/bin/fake-reboot <<"EOF"
#!/bin/sh
n=$(($(cat /etc/fake-reboots 2>/dev/null || echo 0) + 1))
echo "$n" >/etc/fake-reboots
rm -f /run/reboot-required /run/reboot-required.pkgs
if systemctl is-active --quiet docker.service; then
  systemctl stop docker.service
  systemd-run --quiet --on-active=10 systemctl start docker.service
fi
echo "boot-$n" >/etc/fake-boot-id
EOF
    chmod 0755 /usr/local/bin/fake-reboot'
}
install_fake_docker() {
  hx sh -ec '
    printf "#!/bin/sh\nsystemctl is-active --quiet docker.service\n" >/usr/local/bin/docker
    chmod 0755 /usr/local/bin/docker
    printf "[Service]\nExecStart=/bin/sleep infinity\n" >/etc/systemd/system/docker.service
    systemctl daemon-reload'
}

test_reboot() {
  install_fakes
  echo "== no request, no reboot"
  run no-reboot "${fakes[@]}"
  [ "$(reboots)" = 0 ] || fail "rebooted without a request"
  in_log no-reboot "system_update: 0 packages upgraded"

  echo "== a request that may not be followed must be reported"
  ask_reboot
  run pending "${fakes[@]}" -e '{"system_update_reboot": false}'
  in_log pending "system_update: 0 packages upgraded, reboot pending (system_update_reboot is false): linux-base, linux-image-test"
  [ "$(reboots)" = 0 ] || fail "rebooted although system_update_reboot is false"
  unchanged pending

  echo "== a request must reboot the host, without Docker"
  run reboot "${fakes[@]}"
  [ "$(reboots)" = 1 ] || fail "not rebooted once: $(reboots)"
  in_log reboot "system_update: 0 packages upgraded, rebooted"
  run reboot-again "${fakes[@]}"
  [ "$(reboots)" = 1 ] || fail "rebooted again without a request"
  unchanged reboot-again

  echo "== Docker must be waited for when it ran before, and only then"
  install_fake_docker
  ask_reboot
  run docker-stopped "${fakes[@]}" -e system_update_reboot_timeout=60
  in_log docker-stopped "rebooted"
  hx systemctl start docker.service
  ask_reboot
  run docker "${fakes[@]}"
  hx systemctl is-active --quiet docker.service || fail "the run ended before Docker was active"
  ask_reboot
  run docker-no-wait "${fakes[@]}" -e '{"system_update_wait_for_docker": false}'
  if hx systemctl is-active --quiet docker.service; then fail "the run waited for Docker although it must not"; fi
  [ "$(reboots)" = 4 ] || fail "rebooted $(reboots) times, not 4"
}

test_check() {
  echo "== check mode must change nothing and report"
  install_fakes
  hx rm -f /etc/fake-reboots
  publish noix-a 20
  # The host's package lists do not know them yet.
  publish noix-b 20
  ask_reboot
  local a b
  a="$(version_of noix-a)"
  b="$(version_of noix-b)"
  run check --check "${fakes[@]}" -e '{"system_update_hold": ["noix-a"]}'
  in_log check "system_update: 1 package would be upgraded, would reboot: linux-base, linux-image-test"
  expect_version noix-a "$a"
  expect_version noix-b "$b"
  expect_held
  [ "$(reboots)" = 0 ] || fail "check mode rebooted"
  hx test -e /run/reboot-required || fail "check mode removed the request"
}

new_host
# All scenarios by default, on one host; each leaves it usable for the next.
for scenario in ${NOIXDEV_INFRA_SYSTEM_UPDATE_TESTS:-refusals upgrade hold lock reboot check}; do
  case "$scenario" in
    refusals | upgrade | hold | lock | reboot | check) "test_$scenario" ;;
    *) fail "unknown scenario $scenario (refusals, upgrade, hold, lock, reboot, check)" ;;
  esac
done

noix_done
echo "== all system_update tests passed (ubuntu $ubuntu)"
