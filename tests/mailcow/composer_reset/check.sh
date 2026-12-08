#!/bin/sh
# Runs inside php:8.2-cli: roundcube_composer_reset.php must forget only the
# vendor packages installed from source without .git, remove their
# directories, keep everything else and print the names it forgot.
# usage: check.sh <script>
set -eu
script="$1"
fail() { echo "composer reset: $*" >&2; exit 1; }
work="$(mktemp -d)"
cd "$work"
mkdir -p vendor/composer vendor/a/gitless/lib vendor/b/withgit/.git vendor/c/dist plugins/p
cat > vendor/composer/installed.json <<'JSON'
{"packages": [
 {"name": "a/gitless", "installation-source": "source", "install-path": "../a/gitless"},
 {"name": "b/withgit", "installation-source": "source", "install-path": "../b/withgit"},
 {"name": "c/dist", "installation-source": "dist", "install-path": "../c/dist"},
 {"name": "p/plugin", "installation-source": "source", "install-path": "../../plugins/p"}
], "dev": false, "dev-package-names": ["a/gitless"]}
JSON
out="$(php "$script")"
[ "$out" = a/gitless ] || fail "printed '$out', not a/gitless"
[ ! -e vendor/a/gitless ] || fail "vendor/a/gitless is still there"
for d in vendor/b/withgit vendor/c/dist plugins/p; do
  [ -d "$d" ] || fail "$d of a kept package is gone"
done
# shellcheck disable=SC2016 # PHP code, not shell
php -r '$j = json_decode(file_get_contents("vendor/composer/installed.json"), true);
  $n = array_column($j["packages"], "name"); sort($n);
  exit($n === ["b/withgit", "c/dist", "p/plugin"] && $j["dev-package-names"] === [] && $j["dev"] === false ? 0 : 1);' \
  || fail "installed.json is wrong: $(cat vendor/composer/installed.json)"
# Nothing to forget: no output, file unchanged.
sum="$(md5sum vendor/composer/installed.json)"
out="$(php "$script")"
[ -z "$out" ] || fail "a second run printed '$out'"
[ "$(md5sum vendor/composer/installed.json)" = "$sum" ] || fail "a second run changed installed.json"
# No installed.json at all: nothing to do.
cd "$(mktemp -d)"
out="$(php "$script")" || fail "without installed.json it failed"
[ -z "$out" ] || fail "without installed.json it printed '$out'"
echo "composer reset: ok"
