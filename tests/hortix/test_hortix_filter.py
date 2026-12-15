"""Unit tests of plugins/filter/hortix.py (no Ansible needed)."""

import importlib.util
import pathlib
import unittest

_PATH = pathlib.Path(__file__).resolve().parents[2] / "plugins" / "filter" / "hortix.py"
_SPEC = importlib.util.spec_from_file_location("hortix", _PATH)
hortix = importlib.util.module_from_spec(_SPEC)
_SPEC.loader.exec_module(hortix)

MODES = ("hub", "all-in-one", "standalone", "agent")


def base():
    return {
        "hub": {"listen": ":8080", "missed_grace": "30m"},
        "agent": {"timezone": "UTC", "discovery_interval": "1m"},
        "encryption": {"recipients": ["age1aaa"], "keep_private_key": True},
        "targets": [{"id": "s3", "type": "s3"}],
        "policies": [{"id": "nightly", "schedule": "0 3 * * *"}],
        "notifications": [{"id": "mail"}],
        "users": [{"username": "admin"}],
        "credentials": [{"id": "db"}],
    }


def changed(**top):
    new = base()
    for key, value in top.items():
        new[key] = value
    return new


def keys(new, mode, old=None):
    return hortix.hortix_restart_keys(base() if old is None else old, new, mode)


class RestartKeysTest(unittest.TestCase):
    def test_equal_needs_nothing(self):
        for mode in MODES:
            self.assertEqual(keys(base(), mode), [], mode)

    def test_hub_reloads_catalog_users_and_encryption(self):
        new = changed(policies=[{"id": "nightly", "schedule": "0 4 * * *"}],
                      targets=[], notifications=[], users=[], credentials=[],
                      encryption={"recipients": ["age1bbb"], "keep_private_key": False})
        for mode in ("hub", "all-in-one"):
            self.assertEqual(keys(new, mode), [], mode)

    def test_hub_reloads_grace_and_metrics_token(self):
        new = changed(hub={"listen": ":8080", "missed_grace": "1h", "metrics_token_file": "/run/secrets/m"})
        self.assertEqual(keys(new, "all-in-one"), [])

    def test_hub_listen_needs_restart(self):
        new = changed(hub={"listen": ":9090", "missed_grace": "30m"})
        self.assertEqual(keys(new, "all-in-one"), ["hub.listen"])
        self.assertEqual(keys(new, "hub"), ["hub.listen"])

    def test_all_in_one_agent_settings_need_restart(self):
        new = changed(agent={"timezone": "UTC", "discovery_interval": "5m"})
        self.assertEqual(keys(new, "all-in-one"), ["agent.discovery_interval"])

    def test_standalone_reloads_its_policy(self):
        new = changed(targets=[], policies=[], credentials=[],
                      encryption={"recipients": ["age1bbb"], "keep_private_key": True},
                      agent={"timezone": "Europe/Berlin", "discovery_interval": "1m"})
        self.assertEqual(keys(new, "standalone"), [])

    def test_standalone_agent_settings_need_restart(self):
        new = changed(agent={"timezone": "UTC", "discovery_interval": "5m"})
        self.assertEqual(keys(new, "standalone"), ["agent.discovery_interval"])

    def test_standalone_notifications_need_restart(self):
        self.assertEqual(keys(changed(notifications=[]), "standalone"), ["notifications"])

    def test_agent_restarts_on_any_change(self):
        self.assertEqual(keys(changed(policies=[]), "agent"), ["policies"])
        new = changed(agent={"timezone": "Europe/Berlin", "discovery_interval": "1m"})
        self.assertEqual(keys(new, "agent"), ["agent.timezone"])

    def test_unknown_key_needs_restart(self):
        new = base()
        new["foo"] = 1
        for mode in MODES:
            self.assertEqual(keys(new, mode), ["foo"], mode)

    def test_removed_key_counts(self):
        new = base()
        del new["users"]
        self.assertEqual(keys(new, "agent"), ["users"])
        new = base()
        del new["hub"]["listen"]
        self.assertEqual(keys(new, "hub"), ["hub.listen"])

    def test_whole_section_added(self):
        old = base()
        del old["hub"]
        self.assertEqual(keys(base(), "hub", old=old), ["hub.listen"])

    def test_sorted(self):
        new = changed(hub={"listen": ":1", "missed_grace": "30m", "grpc_listen": ":2"})
        self.assertEqual(keys(new, "hub"), ["hub.grpc_listen", "hub.listen"])

    def test_empty_configs(self):
        self.assertEqual(hortix.hortix_restart_keys({}, {}, "hub"), [])
        self.assertEqual(hortix.hortix_restart_keys(None, {"policies": []}, "hub"), [])

    def test_unknown_mode_raises(self):
        with self.assertRaises(Exception):
            hortix.hortix_restart_keys({}, {}, "server")


if __name__ == "__main__":
    unittest.main()
