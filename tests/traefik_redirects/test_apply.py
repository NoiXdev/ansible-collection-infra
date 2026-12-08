"""Tests of traefik-redirects-apply, run as the current user against a
temporary directory (--settings; the sudo rule allows no arguments, so
members cannot use it)."""

import grp
import hashlib
import os
import importlib.util
import json
import pathlib
import subprocess
import sys
import tempfile
import unittest

_FILES = pathlib.Path(__file__).resolve().parents[2] / "roles" / "traefik" / "files" / "traefik-redirects"
APPLY = str(_FILES / "traefik-redirects-apply")
MEMBER = str(_FILES / "traefik-redirects")

try:
    import yaml  # noqa: F401
except ImportError:
    yaml = None

_SPEC = importlib.util.spec_from_file_location("redirects_lib", _FILES / "redirects_lib.py")
lib = importlib.util.module_from_spec(_SPEC)
_SPEC.loader.exec_module(lib)

ONE = "- name: member\n  from: member.test\n  to: https://new.test/member\n"
TWO = ONE + "- name: second\n  from: second.test\n  to: https://new.test/second\n"


class _Env:
    """A temporary list, output and settings file."""

    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        d = pathlib.Path(self.tmp.name)
        self.list = d / "redirects.yml"
        self.output = d / "dynamic" / "group-redirects.yml"
        self.output.parent.mkdir()
        self.settings = d / "settings.json"
        self.settings.write_text(json.dumps({
            "group": "traefik-redirects", "entrypoints": ["web", "websecure"],
            "list": str(self.list), "output": str(self.output), "log": False,
        }))

    def tearDown(self):
        self.tmp.cleanup()

    def run_apply(self, data=b"", *args, env=None):
        return subprocess.run([sys.executable, "-I", APPLY, "--settings", str(self.settings), *args],
                              input=data, capture_output=True, check=False, env=env)

    def submit(self, text, base=None):
        if base is None:
            base = hashlib.sha256(self.list.read_bytes() if self.list.exists() else b"").hexdigest()
        return self.run_apply(("# base: %s\n" % base).encode() + text.encode())



@unittest.skipUnless(yaml, "PyYAML is not installed")
class ApplyTest(_Env, unittest.TestCase):
    def test_apply_valid(self):
        r = self.submit(ONE)
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertEqual(self.list.read_text(), ONE)
        self.assertEqual(self.output.read_text(), lib.render(lib.load_list(ONE)))
        self.assertEqual(self.list.stat().st_mode & 0o777, 0o640)
        self.assertEqual(self.output.stat().st_mode & 0o777, 0o644)

    def test_apply_invalid(self):
        self.submit(ONE)
        before = (self.list.read_bytes(), self.output.read_bytes())
        r = self.submit("- name: Bad\n  from: a.test\n  to: ftp://x\n")
        self.assertEqual(r.returncode, 1)
        self.assertIn(b"to must be an http(s) URL", r.stderr)
        self.assertEqual((self.list.read_bytes(), self.output.read_bytes()), before)

    def test_numeric_name(self):
        # YAML loads 123 as a number; the checks accept it as the name "123".
        r = self.submit("- name: 123\n  from: a.test\n  to: https://new.test/n\n")
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertIn("user-redirect-123:", self.output.read_text())

    def test_regenerate_survives_any_list(self):
        for text in ("- 5\n", "- name: 123\n  from: a.test\n  to: https://new.test/n\n"):
            with self.subTest(text=text):
                self.list.write_text(text)
                r = self.run_apply(b"", "--regenerate")
                self.assertEqual(r.returncode, 0, r.stderr)
                self.assertNotIn(b"Traceback", r.stderr)

    def test_logger_not_taken_from_path(self):
        # sudo may keep the member's PATH; the root side must not run a program from it.
        fake = pathlib.Path(self.tmp.name) / "bin"
        fake.mkdir()
        marker = pathlib.Path(self.tmp.name) / "ran"
        (fake / "logger").write_text("#!/bin/sh\ntouch %s\n" % marker)
        (fake / "logger").chmod(0o755)
        settings = json.loads(self.settings.read_text())
        settings["log"] = True
        self.settings.write_text(json.dumps(settings))
        env = dict(os.environ, PATH="%s:%s" % (fake, os.environ.get("PATH", "")))
        base = hashlib.sha256(b"").hexdigest()
        r = self.run_apply(("# base: %s\n" % base + ONE).encode(), env=env)
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertFalse(marker.exists(), "the root side ran logger from PATH")

    def test_arguments_refused_under_sudo(self):
        # Through sudo the command takes no arguments, whatever the sudo rule says.
        env = dict(os.environ, SUDO_COMMAND=os.path.realpath(APPLY) + " --settings " + str(self.settings))
        base = hashlib.sha256(b"").hexdigest()
        r = self.run_apply(("# base: %s\n" % base + ONE).encode(), env=env)
        self.assertEqual(r.returncode, 3)
        self.assertFalse(self.list.exists())
        r = self.run_apply(b"", "--regenerate", env=env)
        self.assertEqual(r.returncode, 3)

    def test_apply_broken_yaml(self):
        r = self.submit("- name: [a\n")
        self.assertEqual(r.returncode, 1)
        self.assertNotIn(b"Traceback", r.stderr)
        self.assertFalse(self.list.exists())

    def test_stale_base(self):
        self.submit(ONE)
        r = self.submit(TWO, base="0" * 64)
        self.assertEqual(r.returncode, 2)
        self.assertIn(b"changed the list", r.stderr)
        self.assertEqual(self.list.read_text(), ONE)

    def test_no_base_line(self):
        r = self.run_apply(ONE.encode())
        self.assertEqual(r.returncode, 1)
        self.assertNotIn(b"Traceback", r.stderr)

    def test_prev_kept(self):
        self.submit(ONE)
        self.submit(TWO)
        self.assertEqual((self.list.parent / "redirects.yml.prev").read_text(), ONE)

    def test_empty_removes_output(self):
        self.submit(ONE)
        r = self.submit("# nothing\n")
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertFalse(self.output.exists())
        self.assertEqual(self.list.read_text(), "# nothing\n")

    def test_regenerate(self):
        r = self.run_apply(b"", "--regenerate")
        self.assertEqual(r.stdout.strip(), b"unchanged")
        self.submit(ONE)
        self.assertEqual(self.run_apply(b"", "--regenerate").stdout.strip(), b"unchanged")
        self.output.write_text("stale\n")
        self.assertEqual(self.run_apply(b"", "--regenerate").stdout.strip(), b"changed")
        self.assertEqual(self.output.read_text(), lib.render(lib.load_list(ONE)))

    def test_regenerate_invalid_keeps_output(self):
        self.submit(ONE + "- name: alt\n  from: alt.test\n  to: https://n.test\n  entrypoints: [websecure]\n")
        before = self.output.read_bytes()
        s = json.loads(self.settings.read_text())
        s["entrypoints"] = ["web"]
        self.settings.write_text(json.dumps(s))
        r = self.run_apply(b"", "--regenerate")
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertEqual(r.stdout.strip(), b"invalid: alt")
        self.assertEqual(self.output.read_bytes(), before)

    def test_unknown_argument(self):
        self.assertEqual(self.run_apply(b"", "--nope").returncode, 3)


@unittest.skipUnless(yaml, "PyYAML is not installed")
class MemberTest(_Env, unittest.TestCase):
    """The members' command, with its apply call pointed at the test settings."""

    def setUp(self):
        super().setUp()
        s = json.loads(self.settings.read_text())
        s["group"] = grp.getgrgid(os.getgid()).gr_name
        self.settings.write_text(json.dumps(s))
        self.new = pathlib.Path(self.tmp.name) / "new.yml"

    def member(self, *args, editor="true", stdin=b""):
        env = dict(os.environ, TRAEFIK_REDIRECTS_SETTINGS=str(self.settings), EDITOR=editor,
                   TRAEFIK_REDIRECTS_APPLY="%s -I %s --settings %s" % (sys.executable, APPLY, self.settings))
        env.pop("VISUAL", None)
        return subprocess.run([sys.executable, "-I", MEMBER, *args], input=stdin, env=env,
                              capture_output=True, check=False)

    def test_member_apply_and_show(self):
        self.new.write_text(ONE)
        r = self.member("apply", str(self.new))
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertEqual(self.list.read_text(), ONE)
        self.assertIn(b"member.test", self.member("show").stdout)

    def test_member_check(self):
        self.new.write_text("- name: x\n  from: a.test\n  to: ftp://x\n")
        r = self.member("check", str(self.new))
        self.assertEqual(r.returncode, 1)
        self.assertIn(b"to must be an http(s) URL", r.stderr)
        self.assertFalse(self.list.exists())

    def test_member_edit(self):
        self.new.write_text(ONE)
        r = self.member("edit", editor="cp %s" % self.new)
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertEqual(self.list.read_text(), ONE)

    def test_member_edit_no_changes(self):
        r = self.member("edit")
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertIn(b"No changes.", r.stdout)
        self.assertFalse(self.list.exists())

    def test_member_edit_invalid_gives_up(self):
        self.new.write_text("- name: x\n  from: a.test\n  to: ftp://x\n")
        r = self.member("edit", editor="cp %s" % self.new, stdin=b"n\n")
        self.assertEqual(r.returncode, 1)
        self.assertIn(b"to must be an http(s) URL", r.stderr)
        self.assertFalse(self.list.exists())

    def test_member_not_in_group(self):
        s = json.loads(self.settings.read_text())
        s["group"] = "no-such-group-for-tests"
        self.settings.write_text(json.dumps(s))
        r = self.member("show")
        if os.geteuid() == 0:
            self.skipTest("root is always allowed")
        self.assertEqual(r.returncode, 4)
        self.assertIn(b"not in the group", r.stderr)

    def test_member_usage(self):
        self.assertEqual(self.member("rm").returncode, 3)


if __name__ == "__main__":
    unittest.main()
