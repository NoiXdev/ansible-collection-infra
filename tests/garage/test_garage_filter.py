"""Unit tests of plugins/filter/garage.py (no Ansible needed)."""

import importlib.util
import pathlib
import unittest

_PATH = pathlib.Path(__file__).resolve().parents[2] / "plugins" / "filter" / "garage.py"
_SPEC = importlib.util.spec_from_file_location("garage", _PATH)
garage = importlib.util.module_from_spec(_SPEC)
_SPEC.loader.exec_module(garage)

KID = "GK" + "a1" * 12
KID2 = "GK" + "b2" * 12
SECRET = "c3" * 32
SECRET2 = "d4" * 32


def key(**kw):
    out = {"name": "app", "id": KID, "secret": SECRET, "buckets": [{"bucket": "photos", "read": True}]}
    out.update(kw)
    return out


def check(buckets=None, keys=None):
    return garage.garage_check([{"name": "photos"}] if buckets is None else buckets, [key()] if keys is None else keys)


class SizeTest(unittest.TestCase):
    def test_units(self):
        self.assertEqual(garage.garage_size("1G"), 1000000000)
        self.assertEqual(garage.garage_size("1GiB"), 1073741824)
        self.assertEqual(garage.garage_size("500M"), 500000000)
        self.assertEqual(garage.garage_size("2T"), 2000000000000)
        self.assertEqual(garage.garage_size(1234), 1234)
        self.assertEqual(garage.garage_size("1234"), 1234)

    def test_bad(self):
        for bad in ("10X", "", "G", "-1", "1.5G", True, None, 0):
            with self.subTest(bad=bad):
                self.assertIsNone(garage.garage_size(bad))


class CheckTest(unittest.TestCase):
    def assertOneError(self, errors, *parts):
        self.assertEqual(len(errors), 1, errors)
        for part in parts:
            self.assertIn(part, errors[0])
        self.assertNotIn(SECRET, errors[0])

    def test_valid(self):
        self.assertEqual(check(), [])
        self.assertEqual(check(
            [{"name": "photos", "quota_size": "1G", "quota_objects": 100}, {"name": "old.logs", "state": "absent"}],
            [key(create_bucket=True, buckets=[{"bucket": "photos", "read": True, "write": True, "owner": False}]),
             {"name": "gone", "id": KID2, "state": "absent"}]), [])

    def test_bucket_names(self):
        for bad in ("Ab", "-x", "x-", "a..b", "192.168.1.1", "a" * 64, "ab", "a_b", "Photos"):
            with self.subTest(bad=bad):
                self.assertOneError(check([{"name": bad}], []), repr(bad))

    def test_bucket_duplicate(self):
        self.assertOneError(check([{"name": "photos"}, {"name": "photos"}], []), "'photos'", "more than once")

    def test_bucket_case_twin(self):
        errors = check([{"name": "photos"}, {"name": "Photos"}], [])
        self.assertOneError(errors, "'Photos'")

    def test_bucket_entry_keys(self):
        self.assertOneError(check([{"name": "photos", "quota": "1G"}], []), "'photos'", "quota")
        self.assertOneError(check([{"quota_size": "1G"}], []), "name")
        self.assertOneError(check([{"name": "photos", "state": "gone"}], []), "'photos'", "state")
        self.assertOneError(check([{"name": "photos", "quota_size": "10X"}], []), "'photos'", "quota_size")
        self.assertOneError(check([{"name": "photos", "quota_objects": 0}], []), "'photos'", "quota_objects")
        self.assertOneError(check(["photos"], []), "garage_buckets")

    def test_key_id(self):
        self.assertOneError(check(keys=[key(id="GK123")]), "'app'", "id")
        self.assertOneError(check(keys=[key(id="GK" + "A1" * 12)]), "'app'", "id")

    def test_key_secret(self):
        self.assertOneError(check(keys=[key(secret=SECRET[:63])]), "'app'", "secret")
        self.assertOneError(check(keys=[key(secret=None)]), "'app'", "secret")

    def test_key_duplicates(self):
        self.assertOneError(check(keys=[key(), key(id=KID2, secret=SECRET2)]), "'app'", "more than once")
        self.assertOneError(check(keys=[key(), key(name="other", secret=SECRET2)]), KID, "more than once")

    def test_key_entry_keys(self):
        self.assertOneError(check(keys=[key(perms=[])]), "'app'", "perms")
        self.assertOneError(check(keys=[key(state="gone")]), "'app'", "state")
        self.assertOneError(check(keys=[key(create_bucket="yes")]), "'app'", "create_bucket")
        self.assertOneError(check(keys=[key(name="")]), "name")

    def test_key_bucket_entries(self):
        self.assertOneError(check(keys=[key(buckets=[{"bucket": "photos", "read": "yes"}])]), "'app'", "read")
        self.assertOneError(check(keys=[key(buckets=[{"bucket": "photos", "delete": True}])]), "'app'", "delete")
        self.assertOneError(check(keys=[key(buckets=[{"read": True}])]), "'app'", "bucket")
        self.assertOneError(check(keys=[key(buckets=[{"bucket": "photos"}, {"bucket": "photos"}])]), "'app'", "'photos'", "more than once")
        self.assertOneError(check(keys=[key(buckets=[{"bucket": "Bad_Name"}])]), "'app'", "'Bad_Name'")

    def test_key_lists_absent_bucket(self):
        self.assertOneError(check([{"name": "photos", "state": "absent"}]), "'app'", "'photos'", "absent")

    def test_absent_key_needs_no_secret(self):
        self.assertEqual(check(keys=[{"name": "gone", "id": KID, "state": "absent"}]), [])

    def test_not_lists(self):
        self.assertOneError(garage.garage_check("photos", []), "garage_buckets")
        self.assertOneError(garage.garage_check([], {"name": "app"}), "garage_keys")



if __name__ == "__main__":
    unittest.main()
