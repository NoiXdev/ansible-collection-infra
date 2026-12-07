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


def _quotas(entry):
    size = garage_size(entry["quota_size"]) if "quota_size" in entry else None
    return {"maxSize": size, "maxObjects": entry.get("quota_objects")}


def _perm_text(flags):
    return ", ".join(p for p in PERMS if flags[p])


def _key_changes(entry, info, managed, bucket_ids):
    """The calls for one present key; info is its GetKeyInfo, or None."""
    kid, name = entry["id"], entry["name"]
    out = []
    if info is None:
        out.append({"call": "ImportKey", "body": {"accessKeyId": kid, "secretAccessKey": entry["secret"], "name": name},
                    "label": "import key %s (%s)" % (name, kid)})
    elif info.get("secretAccessKey") != entry["secret"]:
        raise GarageError("garage_keys entry %r: key %s exists with another secret. A key's secret cannot change: give the"
                          " entry a new id (and remove the old key with state absent). The secrets are not shown."
                          % (name, kid))
    update = {}
    if info is not None and info.get("name") != name:
        update["name"] = name
    has_create = bool(info and info.get("permissions", {}).get("createBucket"))
    if entry.get("create_bucket", False) != has_create:
        update["allow" if entry.get("create_bucket", False) else "deny"] = {"createBucket": True}
    if update:
        out.append({"call": "UpdateKey", "query": {"id": kid}, "body": update, "label": "update key %s: %s"
                    % (name, ", ".join(sorted(update)))})
    have = {}
    for grant in (info or {}).get("buckets", []):
        have[grant["id"]] = {p: bool(grant.get("permissions", {}).get(p)) for p in PERMS}
    want = {g["bucket"]: {p: bool(g.get(p, False)) for p in PERMS} for g in entry.get("buckets", [])}
    for bucket_name, bid in bucket_ids:
        current_flags = have.get(bid, {p: False for p in PERMS})
        if bucket_name in want:
            desired = want[bucket_name]
            if bucket_name not in managed:
                # An unmanaged bucket: only what the entry lists is added.
                desired = {p: desired[p] or current_flags[p] for p in PERMS}
        elif bucket_name in managed:
            desired = {p: False for p in PERMS}
        else:
            continue
        allow = {p: desired[p] and not current_flags[p] for p in PERMS}
        deny = {p: current_flags[p] and not desired[p] for p in PERMS}
        for call, flags in (("AllowBucketKey", allow), ("DenyBucketKey", deny)):
            if any(flags.values()):
                out.append({"call": call, "body": {"bucketId": bid, "accessKeyId": kid, "permissions": flags},
                            "label": "%s %s for key %s on bucket %s" % ("allow" if call == "AllowBucketKey" else "deny",
                                                                        _perm_text(flags), name, bucket_name)})
    return out


def garage_changes(current, buckets, keys):
    """The admin API calls that make the server match the variables.

    current is {"buckets": [GetBucketInfo of every bucket], "keys": {id:
    GetKeyInfo with its secret}} (only the keys of garage_keys need to be
    there). A bucket the variables create has no id yet: the calls that need
    it come on the next call of this filter, once it exists. Raises
    GarageError, before any call is made, for a key whose secret differs, an
    absent bucket that holds objects, and a key that lists a bucket that is
    neither in garage_buckets nor on the server.
    """
    by_alias = {}
    for info in current.get("buckets", []):
        for alias in info.get("globalAliases", []):
            by_alias[alias] = info
    present = [b for b in buckets if _state(b) == "present"]
    absent = [b for b in buckets if _state(b) == "absent"]
    managed = {b["name"] for b in present}
    for entry in keys:
        if _state(entry) != "present":
            continue
        for grant in entry.get("buckets", []):
            if grant["bucket"] not in managed and grant["bucket"] not in by_alias:
                raise GarageError("garage_keys entry %r lists bucket %r, which is neither in garage_buckets nor on the"
                                  " server" % (entry["name"], grant["bucket"]))
    for entry in absent:
        info = by_alias.get(entry["name"])
        if info is not None and info.get("objects", 0) > 0:
            raise GarageError("garage_buckets entry %r is absent, but the bucket still holds %s objects: Garage deletes"
                              " only an empty bucket. Empty it first, or set it present again"
                              % (entry["name"], info["objects"]))
    creates, quotas, key_calls, deletes = [], [], [], []
    for entry in present:
        info = by_alias.get(entry["name"])
        if info is None:
            creates.append({"call": "CreateBucket", "body": {"globalAlias": entry["name"]},
                            "label": "create bucket %s" % entry["name"]})
            continue
        want = _quotas(entry)
        have = info.get("quotas") or {}
        if want != {"maxSize": have.get("maxSize"), "maxObjects": have.get("maxObjects")}:
            quotas.append({"call": "UpdateBucket", "query": {"id": info["id"]}, "body": {"quotas": want},
                           "label": "set the quotas of bucket %s" % entry["name"]})
    # Every existing bucket but those deleted below, in a fixed order.
    absent_names = {b["name"] for b in absent}
    bucket_ids = sorted((alias, info["id"]) for alias, info in by_alias.items() if alias not in absent_names)
    for entry in keys:
        info = current.get("keys", {}).get(entry["id"])
        if _state(entry) == "absent":
            if info is not None:
                deletes.append({"call": "DeleteKey", "query": {"id": entry["id"]},
                                "label": "delete key %s (%s)" % (entry["name"], entry["id"])})
            continue
        key_calls.extend(_key_changes(entry, info, managed, bucket_ids))
    for entry in absent:
        info = by_alias.get(entry["name"])
        if info is not None:
            deletes.append({"call": "DeleteBucket", "query": {"id": info["id"]},
                            "label": "delete bucket %s" % entry["name"]})
    return creates + quotas + key_calls + deletes


def garage_layout_role(node, zone, capacity):
    """The role to stage for this node, or None when it has the right one.

    node is this node's entry of GetClusterStatus. With capacity empty the
    capacity is the size of the data partition, taken only when the node has
    no role yet: on pooled file systems (ZFS) that size moves with every
    write elsewhere in the pool, and a capacity on one node is only a weight.
    """
    role = node.get("role")
    wanted = garage_size(capacity) if capacity not in (None, "") else None
    if role is None:
        if wanted is None:
            wanted = (node.get("dataPartition") or {}).get("total") or 0
            if wanted <= 0:
                raise GarageError("Garage reports no size of its data partition, so the role cannot derive the"
                                  " capacity of the node. Set garage_capacity (such as 500G)")
        return {"id": node["id"], "zone": zone, "capacity": int(wanted), "tags": []}
    if wanted is None:
        wanted = role.get("capacity")
    if role.get("zone") == zone and role.get("capacity") == wanted:
        return None
    return {"id": node["id"], "zone": zone, "capacity": int(wanted), "tags": role.get("tags") or []}


def garage_changes_error(current, buckets, keys):
    """The message with which garage_changes refuses, or "" when it does not.

    The inputs hold secrets, so the task that reads them runs without a log,
    which would hide a refusal; this hands its message (which holds no
    secret) to a task that fails with it.
    """
    try:
        garage_changes(current, buckets, keys)
    except GarageError as err:
        return getattr(err, "message", None) or str(err)
    return ""


class FilterModule:
    """Ansible filter plugin entry point."""

    def filters(self):
        return {"garage_size": garage_size, "garage_check": garage_check, "garage_changes": garage_changes,
                "garage_changes_error": garage_changes_error, "garage_layout_role": garage_layout_role}
