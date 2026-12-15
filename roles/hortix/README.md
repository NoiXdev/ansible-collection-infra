# hortix

Runs Hortix, backups of labelled Docker containers, in Docker Compose: as a
hub (web interface, API and the gateway agents connect to), an agent for a
hub, both in one container (all-in-one), or a standalone agent without a hub.
Hortix's own configuration comes from `hortix_config` as it is; the role
reloads it when Hortix can take a change over running and recreates the
container when it cannot. The web interface goes behind the `traefik` role,
and agents enroll by a token or from a hub in the same inventory.

Docker comes from the playbook (the `docker` role); the role checks for it.
A hub and all-in-one need `hortix_secret_key` (keep it in a vault). The full
reference is in `meta/argument_specs.yml`, the defaults in
`defaults/main.yml`.

Hortix is at release candidate `1.0.0-rc.1`; the role follows its releases.

## Variables

| Variable | Default | Purpose |
|---|---|---|
| `hortix_mode` | `all-in-one` | `hub`, `agent`, `all-in-one` or `standalone` |
| `hortix_version` | `1.0.0-rc.1` | Hortix release, `X.Y.Z` or `X.Y.Z-pre`; no `latest`, no `v` |
| `hortix_image` | `noixdev/hortix` | Image repository |
| `hortix_dir` | `/opt/hortix` | The compose project: compose file, `config/hortix.yml`, `hortix.env` and `secrets/` (root, 0600) |
| `hortix_project` | `hortix` | Compose project name; its data volume is `<project>-data` |
| `hortix_config` | `{}` | Hortix's configuration file, in Hortix's schema (see below) |
| `hortix_secrets` | `{}` | Name to value: each one the file `/run/secrets/<name>` in the container |
| `hortix_env` | `{}` | Name to value: the container's environment, for `${NAME}` in `hortix_config`; not the `HORTIX_*` names the role sets |
| `hortix_timezone` | `""` | Time zone of the schedules (all but hub); empty: `agent.timezone` of `hortix_config`, else UTC |
| `hortix_start_timeout` | `120` | Seconds a start may take until a hub answers or an agent keeps running |
| `hortix_secret_key` | required (hub, all-in-one) | 64 hex characters (`openssl rand -hex 32`); seals the hub's stored secrets, never changes |
| `hortix_host` | `""` | The web interface through Traefik at this host name; empty: no route |
| `hortix_traefik_network` | `proxy` | Traefik's network |
| `hortix_traefik_entrypoint` | required with a host | The entrypoint of the route, one only a VPN reaches, for example |
| `hortix_traefik_middlewares` | `[]` | Middlewares of the route |
| `hortix_traefik_name` | `hortix_project` | Name of the Traefik router and service |
| `hortix_public_url` | `https://<hortix_host>` | The address browsers use; empty without a host |
| `hortix_bind` | `[]` | Host addresses the web interface is published on: an address (port 8080) or `address:port`, IPv6 in brackets |
| `hortix_grpc_bind` | `[]` | Host addresses the agent gateway is published on, the same forms (port 8443); required for a hub |
| `hortix_grpc_public_addr` | `""` | `host:port` remote agents dial; the hub's certificate names that host. Required with `hortix_grpc_bind` |
| `hortix_agent_name` | `inventory_hostname` | How the hub lists the agent (agent, standalone) |
| `hortix_hub_url` | `""` | agent: the hub's `hortix_grpc_public_addr` |
| `hortix_enroll_token` | `""` | agent: a token from `hortix token create` on the hub, used once |
| `hortix_enroll_hub` | `""` | agent: a hub or all-in-one host of the inventory where the role makes the token |

## Modes

```yaml
# All-in-one: one host backs up its own containers, the web interface on a
# VPN-only entrypoint.
- hosts: backup
  roles:
    - role: noixdev.infra.hortix
      vars:
        hortix_secret_key: "{{ vault_hortix_secret_key }}"
        hortix_host: hortix.example.org
        hortix_traefik_entrypoint: internal
        hortix_config: "{{ hortix_shared_config }}"
        hortix_secrets: {s3_secret: "{{ vault_hortix_s3_secret }}"}
        hortix_env: {S3_ACCESS_KEY: backup}

# Hub with agents on other hosts: the gateway on the hub's VPN address.
- hosts: hortix_hub
  roles:
    - role: noixdev.infra.hortix
      vars:
        hortix_mode: hub
        hortix_secret_key: "{{ vault_hortix_secret_key }}"
        hortix_host: hortix.example.org
        hortix_traefik_entrypoint: internal
        hortix_grpc_bind: ["192.0.2.10"]
        hortix_grpc_public_addr: 192.0.2.10:8443
        hortix_config: "{{ hortix_shared_config }}"

- hosts: hortix_agents
  roles:
    - role: noixdev.infra.hortix
      vars:
        hortix_mode: agent
        hortix_hub_url: 192.0.2.10:8443
        hortix_enroll_hub: hub1          # or hortix_enroll_token

# Standalone: no hub, everything from hortix_config, a key of its own.
- hosts: lonely
  roles:
    - role: noixdev.infra.hortix
      vars:
        hortix_mode: standalone
        hortix_config:
          targets: [...]
          policies: [...]
          encryption:
            recipients: [age1...]
```

An agent of a hub gets its targets, policies and keys from the hub; its own
`hortix_config` holds only agent settings. A standalone agent needs
`encryption.recipients`.

## Configuration and secrets

`hortix_config` is written to `hortix.yml` as it is, in Hortix's schema:
targets, policies, notifications, users, credentials, encryption, agent and
hub settings. No secret may appear in it literally. Refer to a file of
`hortix_secrets` with the field's `_file` form, or to `hortix_env` with
`${NAME}`:

```yaml
hortix_config:
  targets:
    - id: s3
      name: Offsite
      type: s3
      s3:
        endpoint: s3.example.org
        bucket: backups
        access_key: "${S3_ACCESS_KEY}"
        secret_key_file: /run/secrets/s3_secret
hortix_secrets:
  s3_secret: "{{ vault_hortix_s3_secret }}"
hortix_env:
  S3_ACCESS_KEY: backup
```

The role passes its own settings (public addresses, agent name, hub address,
time zone, secret key, enrollment token) through the environment, which wins
over the file; `hortix_env` may not set those names (`HORTIX_SECRET_KEY`,
`HORTIX_ENROLL_TOKEN`, `HORTIX_HUB_URL`, `HORTIX_AGENT_NAME`,
`HORTIX_AGENT_TIMEZONE`, `HORTIX_HUB_GRPC_PUBLIC_ADDR`,
`HORTIX_HUB_PUBLIC_URL`, `HORTIX_DATA_DIR`). Hortix keeps its data in the
volume at `/var/lib/hortix`: `hub.data_dir` and `agent.data_dir` must be that
or unset, and the role refuses anything else.

Every run writes the files to a staging directory first and has the target
version of Hortix check them (`hortix config validate` in a one-off
container of the staged compose project, so with the same environment,
secrets and files as the real one). A refused configuration, a secret still
referred to but no longer set or an unknown time zone for example, stops
the run with Hortix's message and leaves the installation as it was.

## Reload or restart

Hortix reads some settings again on `SIGHUP` and others only on start. The
role compares the old and the new `hortix.yml`:

- hub and all-in-one reload targets, policies, notifications, users,
  credentials, `encryption.recipients`, `encryption.keep_private_key`,
  `hub.missed_grace` and `hub.metrics_token_file`;
- a standalone agent reloads targets, policies, credentials,
  `encryption.recipients`, `encryption.keep_private_key` and
  `agent.timezone`;
- an agent of a hub takes nothing on `SIGHUP` (its policy comes from the hub).

The run waits for Hortix to confirm a reload; one Hortix does not take fails
the run, and the next run recreates the container. Any other change, a
changed secret file, the compose file or the environment recreates the
container; the run names the `hortix.yml` settings that caused it. An agent's container stops with a grace period of two minutes, so a
running backup can start the application containers it stopped again.

## Web interface and gateway

The web interface (port 8080) runs behind Traefik at `hortix_host` on
`hortix_traefik_entrypoint`; Traefik terminates TLS. Put it on an entrypoint
only a VPN reaches. Hortix locks logins per user account, not per address.
`hortix_bind` publishes it on host addresses too (`127.0.0.1` for an SSH
tunnel).

The gateway (port 8443) speaks gRPC with Hortix's own certificate authority
and mutual TLS. It is published only on `hortix_grpc_bind`, the hub's VPN
address for example, and never goes through a TLS-terminating proxy.

## Enrollment

An agent enrolls once, while it has no identity in its data volume:

- `hortix_enroll_token`: a token from `hortix token create` on the hub;
- `hortix_enroll_hub`: a hub or all-in-one host of the same inventory, set
  up by this role. The role makes a token there for one agent, valid for an
  hour.

The token goes to `enroll.env` (root, 0600) for the first start only; once
the agent has enrolled the file is removed and the container recreated
without it. An agent that does not enroll in `hortix_start_timeout` seconds
fails the run with the hub's address and its last log line, and its
container is removed (its configuration holds the token); a new token
enrolls it on the next run. Tokens never appear in the output.

## Secret key and first admin

`hortix_secret_key` seals what the hub stores (its certificate authority,
credentials). The role records its fingerprint (`.secret_key.sha256`) and
refuses a different key before any change. Without the fingerprint (a hub
the role did not set up) it opens the hub's data with the key first and
records it only when that works.

Without `users` in `hortix_config` Hortix logs a setup token on the first
start (`docker compose logs hortix` in `hortix_dir`, the line with
`setup_token`); open `/setup` with it to create the first admin. Users in
`hortix_config` (with `password_file`) need no setup.

Hortix encrypts every archive to the hub's own key plus
`encryption.recipients`. The web interface shows the hub's private key once
(with `encryption.keep_private_key: false` the hub forgets it afterwards):
store it somewhere safe. Without it, or the identity of a recipient, no
archive can be restored.

## Keys per host

On a hub the recipients are the same for every agent of that hub; Hortix
1.0.0-rc.1 has no recipients per host or per policy. A key of its own per
host means a hub or all-in-one per host, or a standalone agent, each with
`encryption.recipients` in its own `hortix_config` (host_vars).

## Updates

A newer `hortix_version` pulls the image and recreates Hortix; the data
volume is kept. A lower version than the installed one is refused before
any change. The role does not back up the data volume itself (the hub's
database and the agents' identities): label Hortix for another backup, or
use the `backrest` role.

`hortix archive list` and `hortix archive inspect <key>` read their target
from `HORTIX_S3_*` variables, not from `hortix.yml`; set them on the command
line, or inspect a downloaded archive file.

## Check mode

`--check` reports which files would change and touches nothing: no token is
made, no file written, no container started or reloaded.
