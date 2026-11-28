# teamspeak

Runs a TeamSpeak voice server, edition 3 or 6, in Docker Compose: the first
start with the privilege key of the Server Admin group, settings that take
effect on a running server, a snapshot before every update and a way back to
it, and the one-time import of an existing server.

Docker comes from the playbook (the `docker` role); the role checks for it.
It needs Docker Compose 2.30 or newer: the env file is read with `format: raw`,
which older versions reject at the first start.
`teamspeak_license_accepted: true` and `teamspeak_query_admin_password` are
required, and with TS6 `teamspeak_query_api_key` too (keep both in a vault).
The full reference is in `meta/argument_specs.yml`, the defaults in
`defaults/main.yml`.

## The two editions

| | TS3 (`teamspeak_edition: ts3`, default) | TS6 (`teamspeak_edition: ts6`) |
|---|---|---|
| Image | `docker.io/library/teamspeak` | `docker.io/teamspeaksystems/teamspeak6-server` |
| Default `teamspeak_version` | `3.13.9` (3.13.0 or newer) | `6.0.0-beta14` (`6.X.Y`, with `-betaN` or `-betaN.M`) |
| State | Stable | Beta; the license ends on a date every few months |
| Architectures | amd64 only | amd64 and arm64 |
| Query the role speaks | Raw query (login with the admin password) | HTTP query (API key in the `x-api-key` header) |

The edition is fixed once installed; there is no migration between the two. A
run with the other edition is refused, also when the data directory holds the
other edition's database. `latest` is refused for both.

TS3 is built for amd64 only. On another architecture the role refuses unless
`teamspeak_ts3_allow_emulation: true`, when it runs the container as
`linux/amd64` under the host's emulation (which has to exist).

## Variables

| Variable | Default | Purpose |
|---|---|---|
| `teamspeak_edition` | `ts3` | `ts3` or `ts6` |
| `teamspeak_version` | edition's default | Image tag; empty is the edition's default; no `latest` |
| `teamspeak_image` | edition's image | Image without a tag |
| `teamspeak_license_accepted` | `false` | Accept TeamSpeak's license; until then the role installs nothing |
| `teamspeak_license_file` | `""` | A `licensekey.dat` on the controller, copied into the data directory (mode 0600) |
| `teamspeak_dir` | `/opt/teamspeak` | The compose project: compose file, env file, records, snapshots; its basename is the project name |
| `teamspeak_data_dir` | `<teamspeak_dir>/data` | The server's data, mounted into the container |
| `teamspeak_data_dir_mountpoint` | `false` | Refuse every run while the data directory is not a mountpoint |
| `teamspeak_bind_ip` | `""` | Host address of voice and file transfer; empty is all addresses |
| `teamspeak_voice_port` | `9987` | Host port of voice (UDP) |
| `teamspeak_filetransfer_port` | `30033` | Host port of file transfer (TCP) |
| `teamspeak_query_bind_ip` | `127.0.0.1` | Host address the SSH query is published on; empty is all addresses |
| `teamspeak_query_ssh_port` | `10022` | Host port of the SSH query |
| `teamspeak_query_raw_port` | `10011` | TS3 only: host port of the raw query (on `127.0.0.1`) |
| `teamspeak_query_http_port` | `10080` | TS6 only: host port of the HTTP query (on `127.0.0.1`) |
| `teamspeak_query_allowlist` | `[]` | IP addresses and CIDRs written to the server's query allowlist besides the role's own |
| `teamspeak_query_admin_password` | required | The serveradmin's query password |
| `teamspeak_query_api_key` | required with TS6 | The serveradmin's HTTP query API key |
| `teamspeak_env` | `{}` | More environment of the container; the settings the role makes itself win |
| `teamspeak_license_warn_days` | `21` | TS6: warn when the license ends within this many days; `0` switches the warning off |
| `teamspeak_import_dir` | `""` | Directory on the host with the data of an existing server, imported once |
| `teamspeak_snapshots_keep` | `3` | Snapshots before updates that are kept |
| `teamspeak_restore_snapshot` | `""` | For one run: restore this snapshot (a directory name in `<teamspeak_dir>/snapshots`) |
| `teamspeak_restore_interrupted` | `false` | For one run: restore the snapshot of an update that did not finish |
| `teamspeak_health_timeout` | `120` | Seconds to wait until the server answers after a start |
| `teamspeak_ts3_allow_emulation` | `false` | TS3 on a host that is not amd64, under emulation |

## Install and the privilege key

The first run creates the directories, the env file, the compose file and the
project's network, starts the server and waits until its query answers with the
role's credentials and its virtual server is on the voice port. Before it
changes anything it checks the four host ports (voice, file transfer, the SSH
query and the plaintext query) and refuses with a message naming the port when
another process holds one, which is the usual case while a server is moved: the
old one has to stop first.

The server prints the privilege key of its Server Admin group once, on its
first start. The role keeps it in `<teamspeak_dir>/admin-privilege-key.txt`
(root only, mode 0600) and never in its output. Use it once in the TeamSpeak
client (Permissions, Use Privilege Key), then delete the file. A later run
neither writes it again nor makes a new key; the record
`privilege-key-written` says the key was handed out. When the first start's log
no longer holds the key, the role asks the server for a new one through the
query.

The server's own log files hold the key too, for both editions: the first
start writes it to a `ts3server_*.log` or `tsserver_*.log` in `logs/` below
`teamspeak_data_dir`. Those files stay until they are rotated or deleted, and
root and the server's uid (9987) can read them. Delete the logs, or the key in
the client's Permissions dialog, after the first use.

## Secrets

The admin password, the API key and `teamspeak_env` live in
`<teamspeak_dir>/teamspeak.env` (root only, mode 0600), which compose reads as
raw `KEY=VALUE` lines, so `$`, `#` and `%` reach the server unchanged. The
compose file holds none of them, and every task that touches one logs nothing.
The password and the API key are refused when they contain whitespace, a quote
or a backslash. A new value in the vault is the server's new password or key on
the next run: the role sets both on every start.

The TS3 image takes the admin password from an environment variable of the
image (read from the root-only env file), not from the command line, where
every user of the host could read it.

`teamspeak_license_file` installs `licensekey.dat` into the data directory. The
role only installs the file; the server decides whether it accepts it, and its
log shows the result.

## Ports and the query

Voice (UDP) and file transfer (TCP) are published on `teamspeak_bind_ip`
(empty: all addresses). The query ports are different:

- The plaintext query the role speaks itself (the raw query of TS3, the HTTP
  query of TS6) is published on `127.0.0.1` only, whatever else is set.
- The SSH query is published on `teamspeak_query_bind_ip` (default
  `127.0.0.1`); set an address, or an empty string for all addresses, to
  reach it from elsewhere.

`teamspeak_query_allowlist` adds IP addresses and CIDRs to the server's query
allowlist, next to `127.0.0.1`, `::1` and the gateway of the project's network.
The allowlist exempts from the server's flood protection; it does not open the
query to anyone.

## Settings on a running server

A run on an installed server writes the files as the variables say and recreates
or restarts the server only for what changed: a new password or API key, the
allowlist, the license file, a port, the compose settings. A rerun without
changes changes nothing.

## TS6 license warning

A TS6 beta license has an end date, which the server prints at every start.
After a healthy start the role reads it and warns when it is closer than
`teamspeak_license_warn_days` (default 21) days; with a date in the past the
warning says the license has ended. `teamspeak_license_warn_days: 0` switches
the warning off. The way out is an update to the next beta
(`teamspeak_version`).

## Updates and snapshots

A newer `teamspeak_version` is an update; an older one is refused, as the
server upgrades its database on start and cannot go back (go back to a
snapshot instead). The new image is pulled first, so a failed pull changes
nothing. Then the role stops the server and takes a snapshot in
`<teamspeak_dir>/snapshots/<UTC time>-<from>-to-<to>/` (root only): a copy of
the data directory with its owners and modes, the compose file and the
version. The new version starts and must answer within `teamspeak_health_timeout`
seconds. The newest `teamspeak_snapshots_keep` snapshots are kept.

When the new version does not come up healthy, the role restores the snapshot,
starts the previous version again and fails the run. Pin another version or
fix the cause, then run again.

A run that stopped during an update (a lost connection, a reboot) leaves
`update-in-progress`:

- Stopped before its snapshot was complete, nothing had changed yet: the next
  run removes the partial snapshot and updates.
- Stopped after the snapshot: every run refuses, naming both versions and the
  snapshot. Set `teamspeak_restore_interrupted: true` for one run to restore
  the snapshot and run the previous version again, or remove
  `update-in-progress` to keep the server as it is. The variable is refused
  when there is no such update.

## Restore

`teamspeak_restore_snapshot: <name>` restores one of the snapshots, for one
run: the name is a directory in `<teamspeak_dir>/snapshots`, for example after
an update that went wrong later. The data it replaces is taken as a snapshot
first, so nothing is lost; `teamspeak_restore_interrupted: true` restores the
snapshot of an interrupted update (the data it replaces stays in
`<snapshot>.replaced`). Both put back the snapshot's compose file and version,
and do nothing else in that run.

- With `teamspeak_data_dir` on a separate volume, a restore or a rollback needs
  about the size of the data free on the filesystem of `teamspeak_dir`: the
  data it replaces and the snapshots live in `<teamspeak_dir>/snapshots`.
- A restore run does not rewrite the env file. Change credentials in a separate
  run, before or after.
- The variable is for one run: a run with `teamspeak_restore_snapshot` still
  set refuses, because that snapshot was restored already.
- A restore that stopped half way leaves a data directory without a database;
  the role then refuses, and the message says to set the variable again.

## Import of an existing server

`teamspeak_import_dir` imports the data of a server of the same edition, once,
into an empty installation:

1. Stop the old server, native or in Docker.
2. Copy its data directory without `logs/` to the target host, and point
   `teamspeak_import_dir` at the copy. It must lie outside `teamspeak_dir` and
   `teamspeak_data_dir` and hold no symbolic links.
3. Run the role with an empty `teamspeak_data_dir`.

The role copies the database, `files/`, `licensekey.dat`, `ssh_host_rsa_key`
and the query allow- and denylists (also under their old names
`*_whitelist.txt` and `*_blacklist.txt`) into the data directory, owned by the
server whatever the owner of the copy was; `logs/` and anything else is left
out. No privilege key is made: the old admins keep their rights. With
`teamspeak_license_file` set it must be the same file as the imported
`licensekey.dat`, else the run is refused.

The role runs virtual server 1 only. An import moves virtual server 1 to the
container's voice port (9987 inside the container, `teamspeak_voice_port` on
the host), whatever port the old server used; a server without virtual server
1 is refused. Once the import is recorded (`<teamspeak_dir>/import-done`)
the variable is ignored, and an import into an installation that exists is
refused. A failed import keeps its marker and stops the server; every later
run refuses until the partial installation is removed as the message says.

## What to back up

The server's data and the snapshots: `teamspeak_data_dir` and
`<teamspeak_dir>/snapshots`, with the server stopped or from a snapshot (the
database is a live SQLite file). `<teamspeak_dir>` also holds the env file with
the secrets, which comes from the playbook's variables.

## Notes

- Voice is UDP and file transfer TCP: open both on a firewall in front of the
  host. Docker publishes the ports itself, past most host firewalls.
- `docker compose logs` in `teamspeak_dir` shows secrets of the first start:
  keep it to yourself.
- `teamspeak_env` is for settings the role does not own (the license, password,
  API key and query switches of the role win).
