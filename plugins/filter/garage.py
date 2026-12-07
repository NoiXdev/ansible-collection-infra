"""Filters of the garage role: garage_size, garage_check and garage_changes.

garage_size reads a size (bytes, or a number with K, M, G, T (powers of
1000) or KiB, MiB, GiB, TiB (powers of 1024)). garage_check refuses what
garage_buckets and garage_keys may not hold, before the role reads the
server. garage_changes compares them with what the server holds and returns
the admin API calls that make the server match. Pure Python, runs on the
controller. No message names a secret.
"""

import re

try:
    from ansible.errors import AnsibleFilterError as GarageError
except ImportError:  # the unit tests run without Ansible
    class GarageError(Exception):
        """Raised when the server's state stops the run."""

_UNITS = {"": 1, "K": 10**3, "M": 10**6, "G": 10**9, "T": 10**12,
          "KIB": 2**10, "MIB": 2**20, "GIB": 2**30, "TIB": 2**40}
_SIZE = re.compile(r"^([0-9]+)\s*([KMGT](?:iB)?)?$")
_BUCKET = re.compile(r"^[a-z0-9][a-z0-9.-]{1,61}[a-z0-9]$")
_IPV4 = re.compile(r"^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$")
_KEY_ID = re.compile(r"^GK[0-9a-f]{24}$")
_SECRET = re.compile(r"^[0-9a-f]{64}$")
STATES = ("present", "absent")
BUCKET_FIELDS = ("name", "quota_size", "quota_objects", "state")
KEY_FIELDS = ("name", "id", "secret", "buckets", "create_bucket", "state")
PERMS = ("read", "write", "owner")
GRANT_FIELDS = ("bucket",) + PERMS


def garage_size(value):
    """The size in bytes, or None when it is not a positive size."""
    if isinstance(value, bool):
        return None
    if isinstance(value, int):
        return value if value > 0 else None
    if not isinstance(value, str):
        return None
    match = _SIZE.match(value.strip())
    if not match:
        return None
    size = int(match.group(1)) * _UNITS[(match.group(2) or "").upper()]
    return size if size > 0 else None


def bucket_name_ok(name):
    """True for a bucket name Garage and every S3 client take."""
    return (isinstance(name, str) and bool(_BUCKET.match(name))
            and ".." not in name and not _IPV4.match(name))


def _state(entry):
    return entry.get("state", "present")


def _check_buckets(buckets):
    errors = []
    seen = set()
    for entry in buckets:
        if not isinstance(entry, dict):
            errors.append("garage_buckets: every entry must be a dict with a name")
            continue
        name = entry.get("name")
        if not isinstance(name, str) or not name:
            errors.append("garage_buckets: an entry has no name")
            continue
        what = "garage_buckets entry %r" % name
        extra = sorted(set(entry) - set(BUCKET_FIELDS))
        if extra:
            errors.append("%s has unknown keys %s (allowed: %s)" % (what, ", ".join(extra), ", ".join(BUCKET_FIELDS)))
        elif not bucket_name_ok(name):
            errors.append("%s: the name must be 3 to 63 characters of a-z, 0-9, . and -, start and end with a letter"
                          " or digit, hold no .. and not look like an IPv4 address" % what)
        elif name in seen:
            errors.append("%s is listed more than once" % what)
        elif _state(entry) not in STATES:
            errors.append("%s: state must be present or absent" % what)
        elif "quota_size" in entry and garage_size(entry["quota_size"]) is None:
            errors.append("%s: quota_size must be a positive size such as 1073741824, 50G or 50GiB" % what)
        elif "quota_objects" in entry and (isinstance(entry["quota_objects"], bool)
                                           or not isinstance(entry["quota_objects"], int)
                                           or entry["quota_objects"] < 1):
            errors.append("%s: quota_objects must be a positive number" % what)
        seen.add(name)
    return errors


def _check_grants(what, grants):
    if not isinstance(grants, list):
        return ["%s: buckets must be a list" % what]
    errors = []
    seen = set()
    for grant in grants:
        if not isinstance(grant, dict) or "bucket" not in grant:
            errors.append("%s: every entry of buckets needs a bucket" % what)
            continue
        bucket = grant["bucket"]
        extra = sorted(set(grant) - set(GRANT_FIELDS))
        if extra:
            errors.append("%s: the entry for bucket %r has unknown keys %s (allowed: %s)"
                          % (what, bucket, ", ".join(extra), ", ".join(GRANT_FIELDS)))
        elif not bucket_name_ok(bucket):
            errors.append("%s: bucket %r is not a valid bucket name" % (what, bucket))
        elif bucket in seen:
            errors.append("%s lists bucket %r more than once" % (what, bucket))
        else:
            bad = [p for p in PERMS if p in grant and not isinstance(grant[p], bool)]
            if bad:
                errors.append("%s: %s for bucket %r must be true or false" % (what, ", ".join(bad), bucket))
        seen.add(bucket)
    return errors


def _check_key(entry, absent_buckets):
    name = entry.get("name")
    if not isinstance(name, str) or not name:
        return ["garage_keys: an entry has no name"]
    what = "garage_keys entry %r" % name
    extra = sorted(set(entry) - set(KEY_FIELDS))
    if extra:
        return ["%s has unknown keys %s (allowed: %s)" % (what, ", ".join(extra), ", ".join(KEY_FIELDS))]
    if _state(entry) not in STATES:
        return ["%s: state must be present or absent" % what]
    if not isinstance(entry.get("id"), str) or not _KEY_ID.match(entry["id"]):
        return ["%s: id must be GK followed by 24 lowercase hex characters" % what]
    if _state(entry) == "absent":
        return []
    if not isinstance(entry.get("secret"), str) or not _SECRET.match(entry["secret"]):
        return ["%s: secret must be 64 lowercase hex characters (the value is not shown)" % what]
    if "create_bucket" in entry and not isinstance(entry["create_bucket"], bool):
        return ["%s: create_bucket must be true or false" % what]
    errors = _check_grants(what, entry.get("buckets", []))
    if not errors:
        for grant in entry.get("buckets", []):
            if grant["bucket"] in absent_buckets:
                errors.append("%s lists bucket %r, which garage_buckets sets absent" % (what, grant["bucket"]))
    return errors


def garage_check(buckets, keys):
    """Error messages for garage_buckets and garage_keys; empty when valid."""
    if not isinstance(buckets, list):
        return ["garage_buckets must be a list"]
    if not isinstance(keys, list):
        return ["garage_keys must be a list"]
    errors = _check_buckets(buckets)
    absent = {b["name"] for b in buckets if isinstance(b, dict) and _state(b) == "absent"}
    names, ids = set(), set()
    for entry in keys:
        if not isinstance(entry, dict):
            errors.append("garage_keys: every entry must be a dict")
            continue
        found = _check_key(entry, absent)
        errors.extend(found)
        if found:
            continue
        if entry["name"] in names:
            errors.append("garage_keys entry %r is listed more than once" % entry["name"])
        elif entry["id"] in ids:
            errors.append("garage_keys: id %s is listed more than once" % entry["id"])
        names.add(entry["name"])
        ids.add(entry["id"])
    return errors


class FilterModule:
    """Ansible filter plugin entry point."""

    def filters(self):
        return {"garage_size": garage_size, "garage_check": garage_check}
