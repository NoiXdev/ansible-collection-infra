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



BID = {"photos": "b1" * 32, "logs": "b2" * 32, "manual": "b3" * 32}


def bucket(name, keys=(), objects=0, max_size=None, max_objects=None):
    """A GetBucketInfo answer."""
    return {"id": BID[name], "globalAliases": [name], "objects": objects,
            "quotas": {"maxSize": max_size, "maxObjects": max_objects},
            "keys": [{"accessKeyId": k, "name": "x", "permissions": dict(p)} for k, p in keys]}


def key_info(kid=KID, name="app", secret=SECRET, create=False, buckets=()):
    """A GetKeyInfo answer with its secret."""
    return {"accessKeyId": kid, "name": name, "secretAccessKey": secret,
            "permissions": {"createBucket": create},
            "buckets": [{"id": BID[b], "globalAliases": [b], "permissions": dict(p)} for b, p in buckets]}


def perms(read=False, write=False, owner=False):
    return {"read": read, "write": write, "owner": owner}


def current(buckets=(), keys=()):
    return {"buckets": list(buckets), "keys": {k["accessKeyId"]: k for k in keys}}


def calls(changes):
    return [(c["call"], c.get("query", {}), c.get("body", {})) for c in changes]


class ChangesTest(unittest.TestCase):
    def changes(self, cur, buckets, keys):
        out = garage.garage_changes(cur, buckets, keys)
        for change in out:
            self.assertNotIn(SECRET, change["label"])
            self.assertNotIn(SECRET2, change["label"])
        return out

    def test_fresh(self):
        got = calls(self.changes(current(), [{"name": "photos", "quota_size": "1G"}],
                                 [key(buckets=[{"bucket": "photos", "read": True, "write": True}])]))
        self.assertEqual(got, [
            ("CreateBucket", {}, {"globalAlias": "photos"}),
            ("ImportKey", {}, {"accessKeyId": KID, "secretAccessKey": SECRET, "name": "app"}),
        ])

    def test_after_create(self):
        """The second pass, once the bucket exists: quota and permissions."""
        got = calls(self.changes(current([bucket("photos")], [key_info()]), [{"name": "photos", "quota_size": "1G"}],
                                 [key(buckets=[{"bucket": "photos", "read": True, "write": True}])]))
        self.assertEqual(got, [
            ("UpdateBucket", {"id": BID["photos"]}, {"quotas": {"maxSize": 1000000000, "maxObjects": None}}),
            ("AllowBucketKey", {}, {"bucketId": BID["photos"], "accessKeyId": KID, "permissions": perms(True, True)}),
        ])

    def test_equal(self):
        cur = current([bucket("photos", [(KID, perms(True, True))], max_size=1000000000)],
                      [key_info(buckets=[("photos", perms(True, True))])])
        self.assertEqual(self.changes(cur, [{"name": "photos", "quota_size": "1G"}],
                                      [key(buckets=[{"bucket": "photos", "read": True, "write": True}])]), [])

    def test_quota_removed(self):
        cur = current([bucket("photos", max_size=5, max_objects=7)])
        self.assertEqual(calls(self.changes(cur, [{"name": "photos"}], [])),
                         [("UpdateBucket", {"id": BID["photos"]}, {"quotas": {"maxSize": None, "maxObjects": None}})])

    def test_owner_by_hand(self):
        cur = current([bucket("photos", [(KID, perms(True, False, True))])],
                      [key_info(buckets=[("photos", perms(True, False, True))])])
        self.assertEqual(calls(self.changes(cur, [{"name": "photos"}], [key()])), [
            ("DenyBucketKey", {}, {"bucketId": BID["photos"], "accessKeyId": KID, "permissions": perms(owner=True)})])

    def test_managed_bucket_not_listed(self):
        cur = current([bucket("photos"), bucket("logs", [(KID, perms(True, True))])],
                      [key_info(buckets=[("photos", perms(True)), ("logs", perms(True, True))])])
        self.assertEqual(calls(self.changes(cur, [{"name": "photos"}, {"name": "logs"}], [key()])), [
            ("DenyBucketKey", {}, {"bucketId": BID["logs"], "accessKeyId": KID, "permissions": perms(True, True)})])

    def test_unmanaged_bucket_left_alone(self):
        cur = current([bucket("photos"), bucket("manual", [(KID, perms(True, True, True))])],
                      [key_info(create=True, buckets=[("photos", perms(True)), ("manual", perms(True, True, True))])])
        self.assertEqual(self.changes(cur, [{"name": "photos"}], [key(create_bucket=True)]), [])

    def test_unmanaged_bucket_listed_only_allows(self):
        cur = current([bucket("photos"), bucket("manual", [(KID, perms(write=True))])],
                      [key_info(buckets=[("photos", perms(True)), ("manual", perms(write=True))])])
        got = calls(self.changes(cur, [{"name": "photos"}], [key(buckets=[
            {"bucket": "photos", "read": True}, {"bucket": "manual", "read": True}])]))
        self.assertEqual(got, [
            ("AllowBucketKey", {}, {"bucketId": BID["manual"], "accessKeyId": KID, "permissions": perms(read=True)})])

    def test_rename_and_flag(self):
        cur = current([bucket("photos")], [key_info(name="x", buckets=[("photos", perms(True))])])
        self.assertEqual(calls(self.changes(cur, [{"name": "photos"}], [key()])),
                         [("UpdateKey", {"id": KID}, {"name": "app"})])
        cur = current([bucket("photos")], [key_info(buckets=[("photos", perms(True))])])
        self.assertEqual(calls(self.changes(cur, [{"name": "photos"}], [key(create_bucket=True)])),
                         [("UpdateKey", {"id": KID}, {"allow": {"createBucket": True}})])
        cur = current([bucket("photos")], [key_info(name="x", create=True, buckets=[("photos", perms(True))])])
        self.assertEqual(calls(self.changes(cur, [{"name": "photos"}], [key()])),
                         [("UpdateKey", {"id": KID}, {"name": "app", "deny": {"createBucket": True}})])

    def test_new_key_with_create_bucket(self):
        got = calls(self.changes(current([bucket("photos")]), [{"name": "photos"}], [key(create_bucket=True)]))
        self.assertEqual(got, [
            ("ImportKey", {}, {"accessKeyId": KID, "secretAccessKey": SECRET, "name": "app"}),
            ("UpdateKey", {"id": KID}, {"allow": {"createBucket": True}}),
            ("AllowBucketKey", {}, {"bucketId": BID["photos"], "accessKeyId": KID, "permissions": perms(read=True)}),
        ])

    def test_secret_mismatch(self):
        cur = current([bucket("photos")], [key_info(secret=SECRET2, buckets=[("photos", perms(True))])])
        with self.assertRaises(garage.GarageError) as caught:
            garage.garage_changes(cur, [{"name": "photos"}], [key()])
        self.assertIn("'app'", str(caught.exception))
        self.assertIn("new id", str(caught.exception))
        self.assertNotIn(SECRET, str(caught.exception))
        self.assertNotIn(SECRET2, str(caught.exception))

    def test_absent_bucket(self):
        cur = current([bucket("photos"), bucket("logs")])
        self.assertEqual(calls(self.changes(cur, [{"name": "photos", "quota_objects": 9}, {"name": "logs", "state": "absent"}], [])), [
            ("UpdateBucket", {"id": BID["photos"]}, {"quotas": {"maxSize": None, "maxObjects": 9}}),
            ("DeleteBucket", {"id": BID["logs"]}, {})])
        self.assertEqual(self.changes(current(), [{"name": "logs", "state": "absent"}], []), [])

    def test_absent_bucket_with_objects(self):
        cur = current([bucket("photos"), bucket("logs", objects=3)])
        with self.assertRaises(garage.GarageError) as caught:
            garage.garage_changes(cur, [{"name": "photos", "quota_objects": 9}, {"name": "logs", "state": "absent"}], [])
        self.assertIn("'logs'", str(caught.exception))

    def test_unknown_bucket(self):
        with self.assertRaises(garage.GarageError) as caught:
            garage.garage_changes(current([bucket("photos")]), [{"name": "photos"}],
                                  [key(buckets=[{"bucket": "nowhere", "read": True}])])
        self.assertIn("'app'", str(caught.exception))
        self.assertIn("'nowhere'", str(caught.exception))

    def test_absent_key(self):
        cur = current([bucket("photos", [(KID2, perms(True))])], [key_info(kid=KID2, name="gone", secret=SECRET2)])
        got = calls(self.changes(cur, [{"name": "photos"}], [{"name": "gone", "id": KID2, "state": "absent"}]))
        self.assertEqual(got, [("DeleteKey", {"id": KID2}, {})])
        self.assertEqual(self.changes(current(), [], [{"name": "gone", "id": KID2, "state": "absent"}]), [])

    def test_order(self):
        cur = current([bucket("logs"), bucket("manual")],
                      [key_info(kid=KID2, name="gone", secret=SECRET2)])
        got = [c[0] for c in calls(self.changes(
            cur, [{"name": "photos"}, {"name": "logs", "state": "absent"}],
            [key(), {"name": "gone", "id": KID2, "state": "absent"}]))]
        self.assertEqual(got, ["CreateBucket", "ImportKey", "DeleteKey", "DeleteBucket"])


class ChangesErrorTest(unittest.TestCase):
    """garage_changes_error: the refusal of garage_changes as text, so that a
    task without a log can hand it to one that fails with it."""

    def test_none(self):
        self.assertEqual(garage.garage_changes_error(current(), [{"name": "photos"}], [key()]), "")

    def test_secret_mismatch(self):
        cur = current([bucket("photos")], [key_info(secret=SECRET2, buckets=[("photos", perms(True))])])
        got = garage.garage_changes_error(cur, [{"name": "photos"}], [key()])
        self.assertIn("'app'", got)
        self.assertNotIn(SECRET, got)
        self.assertNotIn(SECRET2, got)

    def test_absent_bucket_with_objects(self):
        cur = current([bucket("logs", objects=3)])
        self.assertIn("'logs'", garage.garage_changes_error(cur, [{"name": "logs", "state": "absent"}], []))

    def test_exported(self):
        self.assertIn("garage_changes_error", garage.FilterModule().filters())


def node(role=None, total=500 * 10**9):
    return {"id": "n1", "role": role, "dataPartition": {"total": total}}


class LayoutRoleTest(unittest.TestCase):
    """garage_layout_role(node, zone, capacity): the role to stage, or None."""

    def test_no_role_derives_the_capacity(self):
        self.assertEqual(garage.garage_layout_role(node(), "dc1", ""),
                         {"id": "n1", "zone": "dc1", "capacity": 500 * 10**9, "tags": []})

    def test_no_role_with_capacity(self):
        self.assertEqual(garage.garage_layout_role(node(), "dc1", "10G")["capacity"], 10**10)

    def test_derived_capacity_kept_when_the_partition_moves(self):
        role = {"zone": "dc1", "capacity": 500 * 10**9, "tags": []}
        self.assertIsNone(garage.garage_layout_role(node(role, total=499 * 10**9), "dc1", ""))

    def test_set_capacity_changes(self):
        role = {"zone": "dc1", "capacity": 500 * 10**9, "tags": ["x"]}
        self.assertEqual(garage.garage_layout_role(node(role), "dc1", "10G"),
                         {"id": "n1", "zone": "dc1", "capacity": 10**10, "tags": ["x"]})

    def test_set_capacity_equal(self):
        role = {"zone": "dc1", "capacity": 10**10, "tags": []}
        self.assertIsNone(garage.garage_layout_role(node(role), "dc1", "10G"))

    def test_zone_change_keeps_the_capacity(self):
        role = {"zone": "dc1", "capacity": 123, "tags": []}
        self.assertEqual(garage.garage_layout_role(node(role), "dc2", ""),
                         {"id": "n1", "zone": "dc2", "capacity": 123, "tags": []})

    def test_no_partition_size(self):
        with self.assertRaises(garage.GarageError):
            garage.garage_layout_role({"id": "n1", "role": None, "dataPartition": None}, "dc1", "")

    def test_exported(self):
        self.assertIn("garage_layout_role", garage.FilterModule().filters())


if __name__ == "__main__":
    unittest.main()
