"""Filter of the hortix role: hortix_restart_keys.

hortix_restart_keys compares the installed hortix.yml with the new one and
returns the changed keys that Hortix does not apply on a reload (SIGHUP) in
the given mode, as sorted dotted paths. An empty list means a reload is
enough (or nothing changed). Pure Python, runs on the controller.

What a reload applies, from the Hortix source (1.0.0-rc.1):
  hub, all-in-one: the catalog (targets, policies, notifications,
    credentials), users, encryption, hub.missed_grace and
    hub.metrics_token_file (internal/hubserver/reload.go); the rest of hub.*
    is read once at start, and so is the embedded agent's agent.* in
    all-in-one (internal/cli/allinone.go);
  standalone: its policy, built from targets, policies, credentials,
    encryption and agent.timezone (internal/agent/standalone.go); other
    agent.* settings need a restart (internal/cli/agentsignal.go);
  agent: nothing, a connected agent ignores SIGHUP.
Every key not listed needs a restart, the safe default.
"""

try:
    from ansible.errors import AnsibleFilterError as HortixError
except ImportError:  # the unit tests run without Ansible
    class HortixError(Exception):
        """Raised for a mode the role does not know."""

# Sections compared key by key; other top-level keys are compared whole.
_NESTED = ("hub", "agent", "encryption")

_HUB = frozenset({
    "targets", "policies", "notifications", "users", "credentials",
    "encryption.recipients", "encryption.keep_private_key",
    "hub.missed_grace", "hub.metrics_token_file",
})
_RELOADABLE = {
    "hub": _HUB,
    "all-in-one": _HUB,
    "standalone": frozenset({
        "targets", "policies", "credentials",
        "encryption.recipients", "encryption.keep_private_key",
        "agent.timezone",
    }),
    "agent": frozenset(),
}


def _flatten(config):
    """Dotted path -> value: the keys of _NESTED one level down."""
    flat = {}
    for key, value in (config or {}).items():
        if key in _NESTED and isinstance(value, dict):
            for sub, subvalue in value.items():
                flat["%s.%s" % (key, sub)] = subvalue
        else:
            flat[key] = value
    return flat


def hortix_restart_keys(old, new, mode):
    """The changed keys of new against old that a reload does not apply."""
    if mode not in _RELOADABLE:
        raise HortixError("hortix_restart_keys: unknown mode %r" % (mode,))
    before, after = _flatten(old), _flatten(new)
    missing = object()
    changed = [path for path in set(before) | set(after)
               if before.get(path, missing) != after.get(path, missing)]
    return sorted(path for path in changed if path not in _RELOADABLE[mode])


class FilterModule:
    """The hortix role's filters."""

    def filters(self):
        return {"hortix_restart_keys": hortix_restart_keys}
