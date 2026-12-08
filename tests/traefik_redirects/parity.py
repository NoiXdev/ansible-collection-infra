"""Compare the role's rendered redirects (role-<i>.yml) with the library's.

usage: parity.py <library dir> <cases.json> <dir with role-<i>.yml>
Every valid list of cases.json must give the same rule, priority,
entrypoints, regex, replacement and permanent on both sides.
"""

import json
import pathlib
import sys

import yaml

sys.path.insert(0, sys.argv[1])
import redirects_lib  # noqa: E402


def norm(text, prefix):
    http = yaml.safe_load(text)["http"]
    out = {}
    for name, router in http["routers"].items():
        mw = http["middlewares"][name]["redirectRegex"]
        out[name[len(prefix):]] = (
            router["rule"], router["priority"], router.get("entryPoints"),
            mw["regex"], mw["replacement"], mw["permanent"],
        )
    return out


cases = json.loads(pathlib.Path(sys.argv[2]).read_text(encoding="utf-8"))
bad = 0
for i, entries in enumerate(cases["valid"]):
    role = norm(pathlib.Path(sys.argv[3], "role-%d.yml" % i).read_text(encoding="utf-8"), "redirect-")
    lib = norm(redirects_lib.render(entries), redirects_lib.PREFIX)
    for name in sorted(set(role) | set(lib)):
        if role.get(name) != lib.get(name):
            bad += 1
            print("list %d, %s:\n  role:    %s\n  library: %s" % (i, name, role.get(name), lib.get(name)))
print("parity: %d lists, %s" % (len(cases["valid"]), "differences: %d" % bad if bad else "same"))
sys.exit(1 if bad else 0)
