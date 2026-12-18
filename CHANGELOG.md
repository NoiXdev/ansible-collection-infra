# Changelog

## Unreleased

## 0.12.0 — 2026-12-18

- `varnish`: a first install with Varnish Software's 9.1.1 failed: its package starts varnish
  when it is installed, before the role has written the VCL, until systemd's start limit stops
  the unit, and the role's own start was then refused. The role clears that failed state before
  it starts Varnish.
- `mailcow`: with Anubis, a browser without Anubis's cookie got a bare 401 on /SOGo of mailcow
  2026-12 and later: mailcow's /SOGo sends a request without a mailcow login to its login page
  /user with an error_page of its own, which the server's error_page for Anubis's challenge does
  not reach. On such a mailcow (read from its running nginx) the challenge for /SOGo now takes
  mailcow's redirect, and the browser gets the challenge on /user. Older releases keep the
  challenge at /SOGo. A run that updates mailcow writes the nginx files again afterwards, so a
  run across that release ends on the right ones.
- `mailcow`: `mailcow_roundcube_composer_ignore_advisories` (`PKSA-cnsr-z4mf-dxg5`,
  `PKSA-hwqc-tm2g-7g35`): Packagist advisories `composer update` may ignore for Roundcube, set
  only for the update. Roundcube 1.6 requires `masterminds/html5 ~2.7.0`, and every 2.7.x carries
  these two advisories, so composer refused the update to 1.6.21 and the run left the marker of a
  failed update. Every other advisory still stops the update.
- `hortix` (new): Hortix, backups of labelled Docker containers, in Docker Compose as `hub`,
  `agent`, `all-in-one` or `standalone` (`hortix_mode`, default `all-in-one`). `hortix_version`
  (`1.0.0-rc.1`; a lower version than the installed one is refused), `hortix_image`
  (`noixdev/hortix`), `hortix_dir` (`/opt/hortix`), `hortix_project` (`hortix`, data volume
  `<project>-data`). `hortix_config` (`{}`) is Hortix's configuration file as it is, with secrets
  only as files of `hortix_secrets` (`{}`, `/run/secrets/<name>`) or `${NAME}` from `hortix_env`
  (`{}`, not the `HORTIX_*` names the role sets); every run has Hortix validate the staged files,
  with the same environment and secrets, before they replace the installed ones. `hub.data_dir`
  and `agent.data_dir` other than `/var/lib/hortix` (the data volume) are refused. Changes Hortix
  takes over running are reloaded (`SIGHUP`, and the run waits for Hortix to confirm it), others
  recreate the container and the run names them; agents stop with a two-minute grace period. `hortix_timezone` (`""`),
  `hortix_start_timeout` (`120`). Hub and all-in-one: `hortix_secret_key` (required, 64 hex; a
  changed key is refused, checked against a recorded fingerprint or the hub's data),
  `hortix_host` (`""`), `hortix_traefik_network` (`proxy`), `hortix_traefik_entrypoint`
  (required with a host), `hortix_traefik_middlewares` (`[]`), `hortix_traefik_name`
  (`hortix_project`), `hortix_public_url` (`https://<hortix_host>`), `hortix_bind` (`[]`),
  `hortix_grpc_bind` (`[]`, required for a hub) and `hortix_grpc_public_addr` (`""`). Agents:
  `hortix_agent_name` (`inventory_hostname`), `hortix_hub_url` (`""`), and enrollment once by
  `hortix_enroll_token` (`""`) or a token the role makes on `hortix_enroll_hub` (`""`), a hub of
  the same inventory; the token is used for the first start only and never printed.

## 0.11.1 — 2026-12-12

- `traefik`: `traefik_network_ipv6_subnet: auto` takes the shared network as Docker made it. A
  Docker daemon that gives every new network IPv6 (`default-network-opts` in `daemon.json`, as
  `docker_daemon_extra` can set) made the network dual stack even with an empty setting, and every
  later run stopped at the IPv6 check; pinning the subnet Docker chose changed the compose file,
  so Compose tried to recreate the network and left Traefik stopped while another project was
  attached. With `auto` the compose file is the one for an empty value, byte for byte, so switching
  from empty to `auto` recreates and stops nothing; the IPv6 checks are skipped and the run reports
  what the network has (IPv4 only, or dual stack with Docker's subnet). `auto` is matched in lower
  case only; other spellings are refused like any value that is not a subnet. Keep a subnet you
  set yourself: switching it to `auto` changes the compose file, and Compose recreates the
  network. Empty and a subnet behave as before; the refusal of a dual-stack network under an empty
  setting now names `auto`.
- `crowdsec`: the default `crowdsec_traefik_networks` no longer takes
  `traefik_network_ipv6_subnet: auto` for a network. Docker's subnet is not known in advance, so
  the default holds the IPv4 subnet only; set `crowdsec_traefik_networks` to both subnets, the IPv4
  one included.

## 0.11.0 — 2026-12-10

- `garage` (new): Garage, an S3-compatible object store, as a single node behind Traefik.
  `garage_version` (`v2.6.0`, v2.5.0 or newer within v2), `garage_image` (`dxflrs/garage`),
  `garage_dir` (`/opt/garage`), `garage_data_dir` (`/srv/garage/data`), `garage_meta_dir`
  (`/srv/garage/meta`), `garage_db_engine` (`lmdb` or `sqlite`, fixed once installed),
  `garage_rpc_secret` and `garage_admin_token` (required), `garage_region` (`garage`),
  `garage_zone` (`dc1`), `garage_capacity` (empty: the size of the data partition; a weight,
  not a quota), `garage_hostname` and `garage_traefik_entrypoints` (required),
  `garage_traefik_network` (`proxy`), `garage_traefik_middlewares` (`[]`),
  `garage_traefik_priority` (`100`), `garage_ui_hostname` (empty: no router for the web
  interface), `garage_traefik_ui_entrypoints` (required with it, no fallback),
  `garage_traefik_ui_middlewares` (`[]`), `garage_admin_local_port` (`3903`, on `127.0.0.1` for
  the role's calls), `garage_metadata_snapshot_interval` (`6h`), `garage_buckets` and
  `garage_keys` (`[]`), `garage_backups_keep` (`3`), `garage_health_timeout` (`120`). Buckets get
  their quotas exactly, keys exactly their permissions on the buckets in `garage_buckets`;
  buckets and keys made by hand or through S3 are left alone. A changed key secret, an absent
  bucket with objects, a downgrade and v3 are refused before any change. An update backs up
  the metadata and rolls back when the new version does not become healthy.
- `harbor`: Harbor comes back after a reboot. Its compose file gives every service but `log` the
  syslog driver, and Docker does not retry a container whose driver cannot reach `harbor-log`
  yet, so Harbor could stay down until someone started it. The role removes the driver: the
  containers log through the Docker daemon's default driver and limits (`docker logs harbor-core`).
  The `docker` role's default keeps 5 x 20 MB per container; a daemon without limits keeps
  everything, so set some. A default driver that needs a remote or local service at the start of a
  container (syslog or fluentd over TCP) can bring the problem back. `harbor_log_dir` stays, but gets no
  new component logs. The next run recreates the Harbor containers once. Until then, `docker compose --project-name harbor start` brings a Harbor back
  that a reboot left down.
- `harbor`: an upgrade that fails after its backup removes the Harbor containers instead of only
  stopping them, so that a reboot does not start a half-migrated Harbor; `harbor-restore` creates
  them again. Their last logs are kept in `harbor_dir/upgrade-failed.log` (mode `0600`).
- `mailcow`: the Roundcube update to 1.6.21 no longer stops at `composer update` with "The .git
  directory is missing from .../vendor/kolab/net_ldap3". The `-complete` tarball ships some
  packages installed from source without their `.git`, and Composer updates a package the way it
  was installed. Before `composer update` the role forgets such packages inside `vendor/`, so that
  the update installs them again; plugins and their configuration stay. A host whose update failed
  this way keeps `/var/lib/noix-mailcow/update-failed` until it is removed by hand.
- `portainer`: several servers on one host, and a server without the host's Docker.
  `portainer_traefik_name` (default `portainer_project`, server only, with `portainer_host`)
  names the Traefik router and service and, with `-login`, `-login-client`, `-login-all` and
  `-login-total`, the login router and its middlewares, so two servers behind one Traefik no
  longer take each other's routes. `portainer_docker_socket` (default `true`, server only):
  with `false` the server mounts no Docker socket, so it has no local environment and manages only the
  agents added to it; an agent with `false` is refused. With the defaults the compose file of
  an existing server stays byte-identical, and the upgrade recreates nothing. Install a second
  server with a second `include_role` task with its own `portainer_dir`, `portainer_project`,
  `portainer_host`, admin password and agent secret. Switching an existing server to `false`
  leaves its local environment in Portainer, unreachable: remove it under Environments.
  A server with a `portainer_project` other than `portainer` gets new Traefik names on the
  upgrade and is recreated once; references to its old names (`portainer@docker`,
  `portainer-login-client@docker` in your own files) stop working. Set
  `portainer_traefik_name: portainer` to keep them. Changing `portainer_traefik_name` later
  does the same.
- `traefik`: redirects, from Ansible or from a file on the host. `traefik_redirects` (default
  `[]`) takes entries with `name`, `from` (one host or a list), `to` (an http(s) URL), `path` or
  `path_prefix`, `permanent` (default `true`: 301, `false`: 302), `keep_path` (default `true`:
  the rest of the path and the query are appended), `entrypoints` (default: Traefik's default
  entrypoints) and `priority` (default `10000`, above the apps' routers; at most `1000000`, so
  Traefik's own ACME challenge router stays on top). The role writes them
  to `<traefik_dir>/dynamic/redirects.yml` as router and middleware `redirect-<name>`; the file
  provider reads changes live, no container restarts. An empty list removes the file, but only
  one whose first line is the role's marker; someone's own `redirects.yml` stops the run before
  any change. Hand-written redirects go next to it as `custom-*.yml`; the role never writes,
  changes or removes them. Invalid entries are refused before any change, and
  `traefik_dynamic_files` can no longer hold `redirects.yml`, `group-redirects.yml` or
  `custom-*` names. `path_prefix`
  is a string prefix, as Traefik's `PathPrefix`: `/old` also matches `/older` (and with
  `keep_path` sends it to `to` plus `er`); end it with `/` to match only below it. Paths take
  only ASCII path characters, `to` only printable ASCII (percent-encode anything else), and
  `to` has no `?` or `#` while `keep_path` is on. A hand-written
  file with broken YAML stops Traefik from reading any change in the directory, and after a
  restart from loading it at all; check Traefik's log after saving one.
- `traefik`: redirects managed by users without root. Members of `traefik_redirects_group`
  (default empty: off; the role creates the group, you add the users) run `traefik-redirects`
  with `show`, `edit` (the list in `$VISUAL`, `$EDITOR` or nano, as themselves), `apply FILE`
  and `check FILE`. The list, `/etc/traefik-redirects/redirects.yml`, takes the entries of
  `traefik_redirects`, is checked the same way and goes live as
  `<traefik_dir>/dynamic/group-redirects.yml` with routers named `user-redirect-<name>`; an
  invalid list or one someone else changed in the meantime changes nothing. Members get
  passwordless sudo for one root command, `/usr/local/sbin/traefik-redirects-apply`, without
  arguments, nothing else; every change is logged (`journalctl -t traefik-redirects`). The role
  installs `sudo` and `python3-yaml`, renders the stored list again on every run and only warns
  when it no longer passes the checks. Setting the group empty again removes the command and the
  sudo rule; the list and its redirects stay.

## 0.10.0 — 2026-12-02

- `traefik`: `traefik_network_ipv6_subnet` (default empty) gives the shared network an IPv6
  subnet, such as the ULA `fd00:172:31:255::/64`. Without it, Docker's userland proxy accepts
  IPv6 clients and Traefik logs the network's gateway as their address; with it, Docker forwards
  IPv6 like IPv4 and Traefik sees the real one. Needs Docker 27 or later with ip6tables on. The
  role does not convert an existing network: when the network's IPv6 setting differs from the
  variable, it stops before any change and names the steps (`docker compose down` of the projects
  attached to it, `docker network rm`, rerun the role). Any spelling of the subnet works. An invalid subnet is refused too.
- `crowdsec`: `crowdsec_traefik` (default `false`) reads Traefik's access log (the traefik role
  with `traefik_access_log: true`): CrowdSec follows the Traefik container's output through
  Docker (`crowdsec_traefik_container`, default `traefik-traefik-1`), the
  `crowdsecurity/traefik` collection is installed, and the Traefik network
  (`crowdsec_traefik_networks`, by default `traefik_network_subnet` and
  `traefik_network_ipv6_subnet`) is never banned. It needs Docker on the host and refuses
  `crowdsec_bouncer_docker_user: false`.
- `crowdsec`: new scenarios for failed logins in every HTTP access log CrowdSec reads,
  `noixdev/http-login-bf` (per IPv4 address) and `noixdev/http-login-bf-ipv6` (per IPv6 /64),
  one file each in `/etc/crowdsec/scenarios/` (`noixdev-http-login-bf.yaml`,
  `noixdev-http-login-bf-ipv6.yaml`). `crowdsec_http_login_failures`
  lists what counts as a failed login (path, statuses, method, default `POST`); the default is
  Portainer's `POST /api/auth` answered 422, which the hub's brute-force scenarios do not count.
  More than `crowdsec_http_login_capacity` (5) failures faster than one per
  `crowdsec_http_login_leakspeed` (`1m`) ban the client; an IPv6 /64 that holds an allowlisted
  address is not banned. The files are written on every host with
  the crowdsec role, also without HTTP logs (they then never fire); an empty list removes them.
  Malformed entries are refused before the role changes the host.
- `portainer`: logins are limited in Traefik, per client and in total (`portainer_login_limit`,
  default `true`, with `portainer_host`). Portainer's own limiter (10 logins at once, then one a
  second, else 403 for an hour) sees Traefik's address for every client, so one client could lock
  everyone out. Now a client (an IPv4 address or an IPv6 /64) gets 3 logins at once and then one
  every 30 seconds (`portainer_login_client_burst`, `portainer_login_client_interval`), all
  clients together 4 and then one every 5 seconds (`portainer_login_total_burst`,
  `portainer_login_total_interval`); beyond that the answer is 429. The UI, logout and requests
  with an access token are not limited. Values that would let one client use up the total, or
  Portainer's own limiter trigger, are refused before the role changes the host. On the next run
  Portainer is recreated once for its new labels. Traefik starts the counts over whenever its
  configuration changes, so a flood during several changes in a row can still trigger Portainer's
  limiter; restarting Portainer lifts that ban. Scripts that log in with a password more often
  need an access token. With several default entrypoints in Traefik, set
  `portainer_traefik_entrypoint`: each entrypoint with settings of its own counts separately.
- `n8n`: `n8n_runners` (default `false`) runs the Code nodes in external task runners. The n8n
  image has no Python, so Python Code nodes need them. A container of `n8n_runners_image`
  (default `docker.io/n8nio/runners`), always with the tag `n8n_version`, runs beside the main
  instance (`runners`) and beside every worker (`runners-worker-N`), on the compose network only.
  `n8n_runners_auth_token` is required then (at least 32 characters, a secret);
  `n8n_runners_env` holds settings for the runner containers only. With the runners on,
  `n8n_env` must not hold `N8N_RUNNERS_MODE`, `N8N_RUNNERS_AUTH_TOKEN`,
  `N8N_RUNNERS_BROKER_LISTEN_ADDRESS` or `N8N_RUNNERS_BROKER_PORT`; the other `N8N_RUNNERS_*`
  settings stay yours. The launcher configuration in the runners image rules what Code nodes may
  import. Turning the runners on or off and every change of their settings is a reconfigure; an
  update pulls their image before anything stops, and a rollback and `n8n_restore_interrupted`
  bring them back with n8n. With `false` the compose file is the same as before.
- `system_update`: new role that brings all packages of a host up to date (`system_update_upgrade`
  `dist` or `safe`, `system_update_autoremove`), keeps the packages of `system_update_hold` at
  their version for the run only, and reboots when `/var/run/reboot-required` exists
  (`system_update_reboot`, `system_update_reboot_timeout`). After a reboot it waits for Docker when
  that ran before (`system_update_wait_for_docker`). It waits for the locks of apt and dpkg
  (`system_update_lock_timeout`) and ends with one report line per host, which names a pending
  reboot that is switched off. Check mode refreshes the package lists, reports and changes nothing
  else. Run it with `serial: 1`.

## 0.9.0 — 2026-12-01

- `portainer`: `portainer_traefik_middlewares` (default `[]`) attaches Traefik middlewares to the
  UI route, joined into the router's `middlewares` label, such as `anubis@file` to put Anubis in
  front of Portainer. Server only, with `portainer_host`: set on an agent or without
  `portainer_host`, the role stops. A value that is not a list, or an entry that is not a
  middleware name (letters, digits, `.`, `-`, `_`, one optional `@provider`), is refused before the
  role changes the host. Portainer answers 401 when a session ends, so put Anubis in front of it
  in redirect mode (`anubis_public_url`).

## 0.8.0 — 2026-11-29

- `listmonk`: `listmonk_db_password_old` defaults to empty, which means the old role's password
  `listmonk` as before. With ansible-core 2.22 the default's value, a secret option's, was masked
  in every line of the run's output, so each mention of listmonk read `$REDACTED$`.
- `watchtower`: new role that runs Watchtower (`watchtower_image`, default
  `nickfedor/watchtower`, the maintained fork of the archived `containrrr/watchtower`;
  `watchtower_version`, pinned `X.Y.Z`, default `1.23.2`) as one compose project in
  `watchtower_dir` (default `/opt/watchtower`). It needs Docker. By default it updates only
  containers labelled `com.centurylinklabs.watchtower.enable=true` (`watchtower_label_enable`),
  on `watchtower_schedule` (6 fields, seconds first, default `0 0 5 * * *`) in
  `watchtower_timezone` (empty: the host's zone, else `Etc/UTC`), and removes the old image
  (`watchtower_cleanup`). The Docker config directory `watchtower_registry_config_dir` (default
  `/root/.docker`) is mounted read-only with `DOCKER_CONFIG` when it exists, so a new registry
  login is seen at the next update without a restart; log in before the role on a new host, or
  the next run after the login adds the credentials. `watchtower_notification_url` (a secret) and
  `watchtower_env` (further settings, such as `WATCHTOWER_SCOPE` or the HTTP API) go into a
  compose file of mode `0600` and are never logged. `watchtower_state: absent` removes the
  project and its directory. `watchtower_mtu`, `watchtower_cpus` and `watchtower_memory` as in
  the other container roles. Coming from a role that set `watchtower_image` with a tag: set
  `watchtower_version` instead. Without `TZ` before, the schedule ran in UTC; it now runs in the
  host's zone, and `watchtower_timezone: Etc/UTC` keeps the old time.
- `teamspeak`: new role that runs a TeamSpeak voice server in Docker Compose as one project in
  `teamspeak_dir` (default `/opt/teamspeak`). It needs Docker with Compose 2.30 or newer (the env file
  is read with `format: raw`). `teamspeak_edition` is `ts3`
  (default; image `docker.io/library/teamspeak`, `teamspeak_version` default `3.13.9`, 3.13.0 or
  newer, amd64 only) or `ts6` (`docker.io/teamspeaksystems/teamspeak6-server`, default
  `6.0.0-beta14`, a beta whose license ends every few months); `teamspeak_image` overrides the
  image; no `latest`; the edition is fixed once installed. On a host that is not amd64, TS3 is
  refused unless `teamspeak_ts3_allow_emulation` (default `false`) is true. The role installs
  nothing until `teamspeak_license_accepted` (default `false`) is true. `teamspeak_query_admin_password`
  is required, and for TS6 `teamspeak_query_api_key`; both and `teamspeak_env` (default `{}`) go
  into an env file of mode `0600`, never into the compose file or the output, and `$`, `#` and `%`
  in them reach the server unchanged. `teamspeak_license_file` (default empty) installs a
  `licensekey.dat`. Voice (`teamspeak_voice_port`, default `9987`, UDP) and file transfer
  (`teamspeak_filetransfer_port`, default `30033`) are published on `teamspeak_bind_ip` (default
  empty: all addresses); the query the role speaks (`teamspeak_query_raw_port`, default `10011`,
  TS3; `teamspeak_query_http_port`, default `10080`, TS6) is published on `127.0.0.1` only, the
  SSH query (`teamspeak_query_ssh_port`, default `10022`) on `teamspeak_query_bind_ip` (default
  `127.0.0.1`). `teamspeak_query_allowlist` (default `[]`) adds to the query allowlist.
  `teamspeak_data_dir` (default `<teamspeak_dir>/data`) can be a mountpoint
  (`teamspeak_data_dir_mountpoint`, default `false`, refuses every run while it is not). An
  install refuses a port that another process holds, naming it. The privilege key of the Server
  Admin group is written once to `<teamspeak_dir>/admin-privilege-key.txt` (mode `0600`) and not
  again after it is deleted. The server's own logs in `<teamspeak_data_dir>/logs` hold it too (both editions) until they are rotated or deleted: delete them after the first use. A newer `teamspeak_version` is
  an update with a snapshot in `<teamspeak_dir>/snapshots` first (`teamspeak_snapshots_keep`,
  default `3`) and a rollback when the new version does not come up healthy within
  `teamspeak_health_timeout` (default `120` seconds); a downgrade is refused.
  `teamspeak_restore_snapshot` (default empty) restores a snapshot for one run and
  `teamspeak_restore_interrupted` (default `false`) the snapshot of an update that did not finish;
  a restore run changes nothing else, not even the env file. `teamspeak_import_dir` (default empty)
  imports the data of an existing server of the same edition once into an empty installation, with
  virtual server 1 on the container's voice port; a server without it is refused. With TS6
  `teamspeak_license_warn_days` (default `21`; `0` switches it off) warns that the license ends
  soon or has ended.
- Tests: `tests/all.sh -j N` runs up to N entries at the same time within a RAM budget for the
  Docker VM, and `tests/attest.sh` runs with `ATTEST_JOBS` (default 4). `pulsix_agent`,
  `vaultwarden`, `postal`, `waf`, `varnish` and `graylog` run once per Ubuntu release, as the
  entries `<suite>-<release>`, so both releases run at the same time. An entry that fails on a
  network error upstream runs once more from scratch and carries the note "retried after a
  network error". A release's version bump of `galaxy.yml` no longer makes the next attestation
  run every entry, in the plan and in the release check alike. Neither does a change of
  `tests/suites.conf` or `tests/all.sh` that touches only some suites' own lines (their map
  sections, their names and settings in `tests/all.sh`, any comment): those suites run, so a new
  suite runs only itself.

## 0.7.0 — 2026-11-26

- `postal`: new role that runs Postal (`postal_version`, pinned, 3.0.0 or newer, default
  `3.5.0`, no `latest`), a mail delivery platform, as one compose project in `postal_dir`
  (default `/opt/postal`) behind Traefik. It needs Docker and an x86_64 host, as Postal's image
  exists for that architecture only. `postal_web_hostname`, `postal_dns_domain` and
  `postal_db_password` (keep it in a vault) are required. `postal_database` keeps the data in a
  MariaDB container of the project (`mariadb`, default) or on a MariaDB 10.6 or newer server of
  your own (`mariadb_external`, `postal_db_host`, `_port`, `_user`), whose user needs all
  privileges on `postal_db_name` and on the message databases (`<postal_message_db_prefix>-%`);
  every run checks the login, the server and the grants before any change. The mode, and for an
  external server its host, are fixed at install. An install creates the first admin
  (`postal_admin_email`, `postal_admin_password`) and prints the DNS records to set; the keys of
  the installation (`postal_signing_key`, `postal_rails_secret_key`) are generated when empty and
  belong in a vault. An install on a database that already holds Postal's data, or with
  `postal_import_dump` (loaded into the own MariaDB), takes that installation over: it needs both
  keys of the old installation, refuses without them before any change, keeps the data and its
  users and upgrades the schema. The sending API and the tracking domains are routed on
  `postal_traefik_entrypoints`, the web interface on `postal_traefik_ui_entrypoints` (for example
  an entrypoint reachable only from a private network). A customer tracking domain added in Postal
  gets its router and an HTTP-01 certificate on the next run once Postal has verified its CNAME.
  SMTP (`postal_smtp_port`, default 25, and the submission port 587, `0` switches it off) uses
  STARTTLS with the certificate Traefik obtained for `postal_smtp_hostname` (`postal_smtp_tls:
  traefik`; a systemd timer picks up renewals and restarts the SMTP services), certificate files
  (`files`, copied on every run of the role) or none (`"off"`, quoted). Outgoing mail needs port 25 open to the internet, or
  `postal_smtp_relays`. Optional: spam checks with rspamd (`postal_spam`, with
  `postal_rspamd_password`), virus checks with ClamAV (`postal_clamav`), single sign-on through
  OpenID Connect (`postal_oidc`), log shipping over GELF (`postal_gelf`), IP pools and more
  workers. More of Postal's configuration goes through `postal_config_extra`; the keys the role
  owns are refused. The secrets live in files of mode 0440 in `<postal_dir>/config`, not in the
  compose file, the output or a process list; a given key that differs from the installation's
  is refused. Every run checks that Postal is healthy: its containers and health servers, the
  login page, an SMTP greeting (offering STARTTLS unless TLS is off) and a read of its main
  database and of a message database.
  Before an update the role checks the free space, pulls the new image, stops Postal and takes a
  backup in `<postal_data_dir>/backups/` (the compose file, the configuration and one dump per
  database), keeping the newest `postal_backups_keep`, then runs `postal upgrade`. A failed update
  is rolled back (`postal_rollback_timeout` bounds the wait) and writes `update-failed`, which
  blocks that version; after a rollback that failed too it blocks every version until the backup
  is restored by hand. A run that stopped during an update leaves `update-in-progress`: stopped
  during the backup, the next run cleans up and updates; stopped after it, every run refuses until
  `postal_restore_interrupted: true` restores the backup for one run (refused when there is no
  such update) or the marker is removed. A downgrade is refused, and a failed install leaves
  `install-incomplete`, which makes every later run refuse. `/usr/local/sbin/postal-dump` writes
  the same dump for scheduled backups with `backrest` (`dump.type: command`; without an argument
  into `<postal_data_dir>/backups/latest`) and refuses to replace a directory it did not write.
- `traefik`: `traefik_acme_http_resolver: true` adds, with `traefik_acme_challenge: dns`, a second
  certificate resolver named `http` (HTTP-01 on `traefik_acme_http_entrypoint`, the same account
  and storage file) for routers that name it, such as hosts outside the DNS provider's zone; the
  entrypoints keep the DNS-01 resolver. It needs `traefik_acme_email` and the HTTP entrypoint on
  port 80. The default `false` changes nothing; with the `http` challenge it changes nothing
  either.
- `syslog_forward`: new role that forwards the host's logs (what rsyslog takes from the journal,
  narrowed by `syslog_forward_filter`, default `*.*`) to the receivers in `syslog_forward_targets`
  (`host`, `port` default 514, `protocol` `udp` or `tcp` (default), `tls` for TCP with `ca_file` or
  the system's CA bundle and the certificate checked against `host`, `queue_size` in memory and
  `queue_max_disk` on disk for TCP, default 10000 and `512m`) in RFC 5424 format, through one
  drop-in, `/etc/rsyslog.d/60-noixdev-forward.conf`. It installs rsyslog (and rsyslog-gnutls for
  TLS) when missing. Every TCP target gets a disk-assisted queue that keeps messages while its
  receiver is down. `rsyslogd -N1` checks the configuration before rsyslog restarts, within the
  role; a drop-in it refuses is replaced by the previous one and the run fails. A missing
  `ca_file`, `tls`, `queue_size` or `queue_max_disk` on UDP and a target without `host` are
  refused before any change. An empty `syslog_forward_targets` removes the drop-in.
- `graylog`: new role that runs Graylog (`graylog_version`, pinned, 7.0.0 or newer, default 7.2.2)
  with its Data Node and MongoDB (`graylog_mongodb_version`, major 7 or 8, default 8.0.38) as one
  compose project in `graylog_dir` (default `/opt/graylog`), with the web interface behind Traefik
  and no published web port. It needs Docker. `graylog_hostname`, `graylog_root_password` and
  `graylog_password_secret` (16 characters or more) are required; the secrets reach the
  containers as `0600` files, never the compose file, the output or a process list, and a
  `graylog_password_secret` other than the installation's is refused. The first start sets up the
  Data Node without the preflight web interface. `graylog_inputs` (default GELF over UDP on 12201
  and syslog over UDP on 1514) are created, updated in place and deleted by their title prefix
  (`graylog_input_title_prefix`) through Graylog's API, and inputs made in the web interface are
  left alone: `bind` publishes a port on given host addresses only; `traefik` routes a `gelf_http`
  input over HTTPS by its host name and a `gelf_tcp` or `syslog_tcp` input over TLS by its server
  name, with `sni: '*'` for senders that connect to an IP address (on an entrypoint of its own);
  `token` makes a `gelf_http` input take only `Authorization: Bearer <token>`. Two inputs of one
  transport on one port in the container (a port below 1024 is the port plus 10000 there) and a
  TCP input on the server's port 9000 are refused. Every input must run, or the run fails. The
  default index set rotates daily and keeps `graylog_retention_days` (default 30) indices. The
  containers log with the `local` driver, so a daemon that sends its
  logs to Graylog does not send Graylog's own. The role writes a sysctl drop-in for
  `vm.max_map_count` (at least 262144, a higher value kept). Before an update the role checks the
  free space for its backup and a rollback, then takes a backup in
  `<graylog_data_dir>/backups/` (the compose file, the secrets, the state of the inputs, a
  `mongodump` read back, and with `graylog_update_backup_logs`, default on, a copy of the Data
  Node's data), keeping the newest `graylog_backups_keep`; MongoDB's
  `featureCompatibilityVersion` is raised only once the new versions are healthy. A failed update
  is rolled back (`graylog_rollback_timeout`) and writes `update-failed`, which blocks those
  versions; after a rollback that failed too it blocks every version until restored by hand. A
  downgrade, and an update together with a new root password, are refused. A run that stopped
  during an update leaves `update-in-progress`: stopped during the backup, the next run cleans up
  and updates; stopped after it, every run refuses until `graylog_restore_interrupted: true`
  restores the backup for one run or the marker is removed. A failed install leaves
  `install-incomplete`, and an installation without its data (`graylog_data_dir_mountpoint` for a
  volume) is refused.
- `anubis`: redirect mode for traefik mode. Set `anubis_public_url` to the Anubis host's own URL
  (`https://anubis.example.test`, `https://` only, no path or trailing slash) and Anubis answers
  the challenge on that host and sends the browser back to the protected one, so 401s from
  protected apps pass through unchanged (no `anubis-challenge`; the chain is `anubis-strip` and
  `anubis-check`). `anubis_cookie_domain` (new; the domain the pass cookie is valid for, no port,
  at least one dot) is required with it, the Anubis host and every `anubis_redirect_domains` entry
  must lie within it, and `anubis_private_key` must be set (servers that share a cookie domain
  must share the key). In redirect mode `anubis_traefik_entrypoints` names the entrypoints that
  serve the Anubis host, the `/.within.website/` routers match that host only, and such an
  entrypoint must not carry `anubis@file` (refused when `traefik_entrypoints` is set); routers on
  other entrypoints may use `anubis@file` without being listed. The role's policy drops the
  `anubis-own-paths` rule in this mode. The run is refused, before any change, for
  `anubis_public_url` outside traefik mode or not `https://host[:port]`, an empty
  `anubis_cookie_domain` or `anubis_private_key`, `anubis_cookie_domain` without
  `anubis_public_url`, hosts outside the cookie domain, and `COOKIE_DOMAIN` or
  `COOKIE_DYNAMIC_DOMAIN` in `anubis_env` (same-host mode may still set `COOKIE_DOMAIN`), a line
  break in `anubis_public_url` or `anubis_cookie_domain`, and a port outside 1 to 65535. With
  `traefik_entrypoints` defined (as a play or group variable) it also refuses a TCP entrypoint that
  publishes the port of `anubis_public_url` (`host_port`, else `port`; 443 without a port) and
  carries `anubis@file`, whether `anubis_traefik_entrypoints` names it or not (the Anubis host
  would redirect to itself), and an `anubis_traefik_entrypoints` that names none of the entrypoints
  publishing that port (no router for the Anubis host); when none publishes it, the check passes.
  The Anubis host needs the same address families (A and AAAA) as every protected host, because
  Anubis ties the pass cookie to the visitor's address. The
  protected apps must be served over HTTPS as well; DNS and the certificate of the Anubis host are
  not handled by the role. Existing setups without `anubis_public_url` are unchanged.
- `pulsix_manager`: starting the finished enrollment containers of the workers is no longer reported
  as a change on every run; a recreate of them or a change to any other service still is.
- `harbor`: Harbor v2.16.0 is supported and covered by the test suite, and it is the new default
  `harbor_version` (was `v2.15.4`). A host that does not set `harbor_version` upgrades to v2.16.0
  on its next run, with the usual backup before the upgrade.
  From v2.16.0 Harbor blocks webhooks to loopback, link-local and cloud metadata addresses.
- `portainer`: the errors of a failed registration no longer show credentials in
  `portainer_agent_register_url` (`https://user:password@host`) and mask the access token in the
  answer of the server. The registration itself still uses the URL as given. A URL with an
  unencoded `/`, `?` or `#` in its user name or password is refused up front; percent-encode
  reserved characters there.
- `n8n`: the rollback of a failed update now fails when `docker stop` of a container of the stack
  fails without a message; only "No such container" (it exited meanwhile) is still ignored.
- `pulsix_agent` (new role): installs the Pulsix agent from a pinned release (`pulsix_agent_version`,
  default `0.1.0-rc.4`; `pulsix_agent_download_url` for another source) on Ubuntu 24.04 and 26.04,
  `x86_64` and `aarch64`. The binary is checked against its `.sha256` before it is used, runs as a
  systemd unit, and is enrolled with `pulsix_agent_manager_addr` (IPv6 hosts in brackets) and a
  token. Tokens are per host (`pulsix_agent_enroll_tokens`, keyed by inventory host name, wins) or
  shared (`pulsix_agent_enroll_token`); they are passed at run time, never stored, and are not left
  in the agent's environment file or process after enrollment. When the agent does not start or
  does not enroll, the run fails, the token is removed from the host and the agent is stopped; the
  message points to `journalctl -u pulsix-agent`. An agent that does not stay up for 10 seconds
  fails the run as well. Removing other monitoring is opt-in: list `netdata`, `zabbix_agent` and/or
  `checkmk_agent` in `pulsix_agent_remove`. Only then does the role also prove that the agent holds
  a connection to the manager; a lost connection, a stream failure or a refused certificate fails
  the run, and nothing is removed. After the proof the role removes exactly the listed tools
  completely. It refuses a purge that would also remove, install or upgrade other packages
  because they depend on a tool's packages, and names them. On a shared Zabbix host (any other
  `zabbix-*` package except `zabbix-release` in a state other than `not-installed`, including a
  server that was removed with its configuration files kept and a manually installed
  `zabbix-sender` or `zabbix-get`) the shared configuration, package sources, `zabbix-release` and
  `zabbix` user stay, while auto-installed `zabbix-sender` and `zabbix-get` are purged with the
  agent. The test suite `pulsix_agent` runs against a stub agent and manager, not a real one: enrollment against a
  real manager is not part of the tests. Its scenario `release_match` runs on the controller, once
  per run, needs network access, and fails when the pinned release and the role's unit file or
  failure lines disagree.
- `backrest`: new role that installs Backrest 1.14.1 (restic with a web UI) from the
  checksum-verified release as the systemd service `backrest`, and owns its `config.json`: one
  repository (`backrest_repo_uri`, `backrest_repo_password`, `backrest_repo_env`), one plan with
  retention, prune and check schedules, and the web logins of `backrest_users` (the base64 of a
  bcrypt hash; the UI always requires a login). `backrest_apps` lists the apps to back up: paths,
  a PostgreSQL dump from a running Compose service, or a command dump whose `dump.output` must be
  a directory. An app that fails is left out of the snapshot while the healthy apps are still
  backed up; the backup then shows as failed and one report goes out (`backrest_notify_type`
  `discord` or `healthchecks`, no generic webhooks; the URL is a secret kept in `0600` files;
  Healthchecks also gets a success ping after every complete backup). A dump that the backup did
  not write never enters a snapshot, and an app whose `requires_path` vanishes after it was
  active fails the backup until the next run. The plan lists only the dump directory; the other
  paths reach restic at each backup through a file of the paths that exist, so one missing path
  does not stop the snapshot of the rest.
  Plans changed in the UI are put back by the next run; a new app is backed up after the next run;
  a changed configuration waits for a running backup. The run fails when the last good backup is
  older than `backrest_max_age_hours`. Nothing secret reaches the output or a process list.
  Needs `docker` only for Compose dumps.
- `php`: the role installs PHP from packages.sury.org instead of the ondrej/php PPA, and supports
  Ubuntu 24.04 and 26.04 (`noble` and `resolute`). The source is
  `/etc/apt/sources.list.d/sury-php.sources`, the key `/etc/apt/keyrings/sury-php.gpg`, the pin
  `/etc/apt/preferences.d/sury-php` and the unattended-upgrades file
  `/etc/apt/apt.conf.d/52noixdev-php-sury`; the four files of the PPA setup (`ondrej-php.sources`,
  `ondrej-php.asc`, `preferences.d/ondrej-php`, `52noixdev-php-ppa`) are removed on the switch. A
  host that has PHP from the PPA switches on its next run. The switch itself changes no PHP
  package and restarts or reloads no pool, and the unattended-upgrades file for packages.sury.org
  is in place before the PPA goes, so a run that fails after the switch leaves PHP with its
  security updates. The packages move to packages.sury.org with the next unattended-upgrades run;
  in the default per-pool mode the apt hook restarts the pools of a version one at a time; in
  classic mode (`php_fpm_per_pool_service: false`) the package's own restart applies. Many
  extensions (such as `redis`, `apcu`, `imagick`, `igbinary`, `memcached`, `xdebug` and `mongodb`)
  have a build on packages.sury.org that sorts below the PPA's build of the same release: they
  keep the PPA's build until packages.sury.org has a newer release of them, and are never
  downgraded. The run is refused, and the host stays on the PPA, when packages.sury.org lacks a
  package the host has from the PPA, also an installed build the PPA has replaced since (checked
  2026-11-19, on 24.04: `sqlsrv`, `libvirt-php`, `tideways`, `pinba` for 8.2, `opentelemetry` and
  `swoole` for 8.0 and 8.1, `php-imap`, `php-pspell` and `php-pear`). On 26.04 packages.sury.org
  also lacks extensions that 24.04 has (`uopz` and `zmq`, checked 2026-11-19); listing one makes
  the install fail, naming the package. A host with `php_versions` empty keeps the PPA; the role
  does not touch the repository then. `php_apt_key_url` is fetched and checked against
  `php_apt_key_fingerprint` on every run, from packages.sury.org by default also when
  `php_apt_url` names a mirror (a host that reaches only the mirror sets it as well); a file with a
  different key, or with another key besides the pinned one, leaves the key in place and stops
  the run, and so does an expired key. The run is refused, before any change, for the PPA's
  values in `php_apt_url`, `php_apt_key_url` or `php_apt_key_fingerprint`, for another source
  file that enables packages.sury.org/php or the URL in `php_apt_url` (two entries with different
  keys stop apt for every source; this also catches a `php_apt_url` that points at a mirror of
  the PPA), and for Ubuntu's own `php<v>-*` packages of a version in `php_versions`, also at a
  version an Ubuntu update has replaced. The unattended-upgrades origin is `deb.sury.org`; it
  also matches another repository of packages.sury.org that a host added itself.
- `vaultwarden`: new role that runs Vaultwarden (`vaultwarden_version`, pinned, 1.37.0 or newer,
  no `latest` or `-alpine`), a password vault for the official Bitwarden apps, as one compose
  project in `vaultwarden_dir` (default `/opt/vaultwarden`), behind Traefik with no published port.
  It needs Docker. `vaultwarden_hostname` is required. `vaultwarden_database` keeps the vault in
  SQLite (default), in a PostgreSQL 18 or newer container of the project (`postgres`) or on a
  PostgreSQL 15 or newer server of your own (`postgres_external`, `vaultwarden_db_host`,
  `_port`, `_name`, `_user`, `vaultwarden_db_sslmode`), with `vaultwarden_db_password` required for
  both. An external database must be owned by the user and empty on install, and the role runs
  the PostgreSQL client of the server's major from the repository of `vaultwarden_postgres_image`.
  The mode, and for an external server its host, port and database, are recorded at install: a
  run with another mode or another database is refused, as Vaultwarden would start an empty vault
  there. Signups are off (`vaultwarden_signups_allowed`); users join by invitation, with
  `vaultwarden_invitation_org_name` and mail through `vaultwarden_smtp`. The admin page is on only
  with `vaultwarden_admin_token_hash`, an Argon2id hash (a plain token is refused), behind a
  router of its own (the vault's router leaves `/admin` to it) with
  `vaultwarden_traefik_admin_entrypoints` and `vaultwarden_traefik_admin_middlewares`. Push
  notifications through Bitwarden's relay take `vaultwarden_push_installation_id` and `_key`
  (both or neither) and `vaultwarden_push_region` (`us` or `eu`). More settings go through
  `vaultwarden_env`; the ones the role sets itself, every `PUSH_*`, `SMTP_*`, `ROCKET_*` and
  `*_FILE` key, and keys without a value are refused. The
  secrets (the admin hash, the database URL with the password percent-encoded, the SMTP password,
  the push key) live in `0600` files, not in the compose file, the output or a process list; a
  changed setting, a secret among them, restarts Vaultwarden, also on the run after one that
  stopped before the restart.
  A `config.json` written by a save on the admin page, which would override the role's settings,
  makes every run refuse and name its keys (not its values). The data lives in
  `vaultwarden_data_dir`, which can be a `base_mounts` volume (`vaultwarden_data_dir_mountpoint`;
  a path with a comma is refused); a run that finds the installation without its data refuses in
  every state. Every run checks that Vaultwarden is healthy and reads its database. Before an
  update the role takes a backup in `<vaultwarden_data_dir>/backups/` (the compose file, the
  secrets, the data without the icon cache and with PostgreSQL a dump), keeping the newest
  `vaultwarden_backups_keep`. A failed update is rolled back (`vaultwarden_rollback_timeout`
  bounds the wait) and writes `update-failed`, which blocks that version; after a rollback that
  failed too it blocks every version until the backup is restored by hand. A run that stopped
  during an update leaves `update-in-progress`: stopped during the backup, the next run cleans up
  and updates; stopped after it, every run refuses until `vaultwarden_restore_interrupted: true`
  restores the backup for one run (refused when there is no such update) or the marker is
  removed. A downgrade is refused, and a failed install leaves `install-incomplete`, which makes
  every later run refuse.
- `waf`: new role, a web application firewall in front of web apps. One container (`noixdev-waf`,
  compose project `waf` in `waf_dir`) knows each site of `waf_sites` by its `domains` and forwards
  its requests to the site's `backend` after the checks. Two modes, one per host:
  `waf_mode: traefik` (the default) joins Traefik's network at the fixed address
  `waf_traefik_address` (`172.31.255.253`), publishes no port and writes the service `waf` and a
  router `waf-<site>-<n>` per entry of a site's `routers` (priority 1000 by default, its
  `middlewares` such as `anubis@file` run before the WAF) to `waf.yml` in Traefik's file provider
  directory; a router of your own can use the service `waf@file` instead. `waf_mode: host` listens
  on `127.0.0.1:waf_host_port` (8930) only, for the `nginx` role's sites with `waf: true`, with
  nginx's inner listener `127.0.0.1:8931` as the default backend and an optional `backend_fallback`
  (another loopback URL, used only while the backend refuses or times out). Per site: `mode`
  (`detect`, the default, logs only; `block` answers 403 over the anomaly threshold; `off` forwards
  without inspection), `paranoia` and `detection_paranoia` (1 to 4, default `waf_paranoia` 1),
  `anomaly_inbound` and `anomaly_outbound` (5 and 4), `allowed_methods` and `allowed_content_types`
  (added to the defaults), `request_body_limit` (`waf_request_body_limit`, 4 MiB: in `block` a
  larger body answers 413; in `detect` a request whose body length is over it, and a chunked
  request, passes without any inspection, logged, since the engine would read the body whole into
  memory; bodies are spooled to `waf_dir/spool` on disk; a site that takes larger uploads raises
  its own `request_body_limit` and sizes `waf_memory`, default 512M, for `waf_workers` (2) ×
  (45M + 45 × the largest `request_body_limit`), 450M with the defaults), `bypass_paths` (path
  prefixes without inspection) and `exclusions` (`remove_tags`, `remove_ids` and
  `remove_targets` for a path prefix, `/` for the whole site).
  Paths are matched on the normalized path, so `/v2/../admin` never gets the bypass of `/v2/`, and
  a bypass or exclusion answers 400 to a raw path that does not itself start with its prefix
  (`/a/%2e%2e/v2/x`) or has a `..` segment. A request with `waf_arguments_limit` (1000) arguments
  or more, a multipart body that fails strict parsing and an internal error of the engine are
  refused (logged in `detect`). A site's settings follow its `Host` like nginx's server block does,
  with any port or a trailing dot. Raw rules go into `waf_rules_before` and `waf_rules_after` (rule
  IDs 5000000-5099999 are the role's). The log (`docker logs noixdev-waf`) has one JSON line per
  event with the client address, the request line, the status and the matched rules, never request
  headers or bodies; headers and cookies whose names mark credentials (such as `Authorization`,
  `Cookie`, API keys and session cookies) are not inspected, so no rule copies them into the log.
  `noix-waf-report [--since 24h] [site]` lists per site the matched rules with count, message and
  example requests, to see whether a site in `detect` is clean before it switches to `block`. Every
  setting is checked before any change, and each refusal names the variable and the site; new
  settings are tested in a throwaway container before they replace the running ones, and a failed
  test leaves the running WAF as it was. Each run reports the rule set's and the engine's versions
  in `waf_image`, and `--check` shows a change without making it. While the WAF is down its sites
  answer 504 behind Traefik and 502 on the host's nginx, never the backend; the next run starts it
  again. Response bodies are not inspected, and there is no entrypoint-wide mode. Needs Docker.
  CRS plugins: `waf_plugins` (default `[]`) lists plugins by `name` (`^[a-z0-9][a-z0-9-]*$`, at
  most 64 characters, unique, not `empty`), each either an archive (`url`, `https://`, `.tar.gz`
  or `.tgz`, with its `sha256`, 64 lower-case hex digits) or a directory on the controller
  (`src`, relative to the playbook's `files/` like a role's); exactly one of the two, and
  `sha256` only with `url`. A site loads plugins with `plugins` (names from `waf_plugins`, each
  once, default `[]`) and sets them with `plugin_settings` (plugin name, then setting, then value;
  default `{}`): a setting is `^[a-z0-9_]+$`, not `enabled`, and its value a whole number or a
  string of `[A-Za-z0-9_.:/-]`. A plugin is on for the sites that list it and off for every other
  site, where the role also removes its rules by rule ID, so a plugin that does not check its own
  switch stays quiet there; a request that matches no site runs no plugin rule. A plugin is read
  from `<name>-config.conf`, `<name>-before.conf` and `<name>-after.conf` (at least one), from
  `plugins/` or the top of `src`, or of an archive that may have one top-level directory (GitHub's
  `<repo>-<version>/`). Archives are cached in `waf_dir/plugin-cache/<sha256>.tar.gz` and checked
  against the SHA-256 before use, so a run with the same checksum downloads nothing; an archive
  is a gzip-compressed tar (`.tar.gz` or `.tgz`), not a `.zip`. A plugin file may hold `SecRule`,
  `SecAction` and `SecMarker` only, one directive per line (no `Sec…` or `Include` word after the
  first word outside double quotes, also not after a `\` continuation, and no comment inside a continued directive),
  `SecMarker` with one name, every rule with exactly one `id` in 9500000-9999999 (the CRS plugin
  registry range), no `ctl:auditEngine` or `ctl:auditLogParts`, no `%{REQUEST_HEADERS…}` or
  `%{REQUEST_COOKIES…}` macro and no `FULL_REQUEST` target, no chain left open and no comment
  ending in `\` that a directive follows; two plugins may not share rule IDs. Plugin rules do not
  look at headers and cookies that carry credentials, like the rule set's, and cannot copy them
  into the log through a macro; what else a plugin logs is its own business on the sites that
  list it. The run is refused, before any change,
  for each of these, for a download that fails (`waf: plugin <name>: ` and the reason, or `the
  archive at <url> does not have sha256 <sha256>`) and for a plugin that fails the test in the
  throwaway container, which leaves the running WAF and its files as they were. The role's own
  rule IDs lie in 5000000-5099999 (global rules 50999xx, the site rules 5000000 + 100 × the
  site's index), clear of the plugin range, so a plugin rule ID cannot meet one; the log and
  `noix-waf-report` show them.
  Covered by the new test suite `waf` (Ubuntu 24.04 and 26.04). The `traefik` role is unchanged:
  without the `waf` role, Traefik's files stay as they were.
- `nginx`: a site with `waf: true` (default `false`) is inspected by the `waf` role in host mode
  on the same host (`nginx_waf_port`, default 8930, the `waf` role's `waf_host_port`). Its public
  server block keeps TLS, the rate limit, Basic auth, the hardening, the headers, Anubis and the
  error pages for nginx's own answers, logs each request once and sends every request to the WAF;
  the WAF's answers, its 403 too, pass unchanged. The WAF sends what it lets through to the site's
  inner server block on the shared loopback listener `127.0.0.1:nginx_inner_port` (default 8931),
  which serves the content (PHP, proxy or static files) with the client's address, and PHP's
  `HTTPS` and `SERVER_PORT` of the public block. While the WAF does not answer, the site answers
  502, never its content. The new site key `inner_extra` is raw config inside that inner block
  (refused on a site without `waf` or `varnish`); `extra` stays in the public block, where a
  `location` is not behind the WAF and the site's `root` is not set, so directives for the
  content (such as `fastcgi_read_timeout`) belong in `inner_extra`. The run is refused before any
  change while the
  WAF does not answer on `127.0.0.1:nginx_waf_port`, or answers that no `waf_sites` entry lists a
  site's first domain, and when `nginx_anubis_port`, `nginx_waf_port` and `nginx_inner_port` are
  not three different ports or `nginx_inner_port` is 80 or 443. Waf sites answer
  `/.noix-front-probe` with 204 (the role's check through the WAF). Existing setups are unchanged:
  without a site with `waf: true` the rendered config is the same as before and nothing reloads.
- `varnish`: new role that installs Varnish Cache 9.1 (`varnish_version`) and `varnish-modules`
  from Varnish Software's repository on Ubuntu 24.04 and 26.04, pinned to the series and updated
  within it by unattended-upgrades, as a cache in front of the `nginx` role's sites. It listens on
  `127.0.0.1:6081` (`varnish_port`) only and asks nginx's inner server (`127.0.0.1:8931`,
  `varnish_backend_port`) for what it does not have; 512M of memory (`varnish_memory`) and a
  bounded transient storage (`varnish_transient_memory`, 128M). `varnish_sites` is the complete
  list of cached sites: `name` (the nginx site's), `profile` (`generic`, `shopware` or `typo3`),
  `purge_token` (required, at least 32 characters, unique), `microcache`, `health_path` with
  `health_host`, `debug_header` and `strip_cookies`; a site that is not listed is not cached. Only
  a response the app makes cacheable (`max-age`, `s-maxage` or `Expires`, without `private`,
  `no-cache` or `no-store`) is stored, for the app's TTL; a page without such headers is not
  cached unless the site sets `microcache` (1 to 300 seconds, for anonymous `GET`/`HEAD` with a
  200, 301 or 404 without `Surrogate-Control: no-store`, never with `shopware`). Responses with
  `Set-Cookie`, 5xx and `Vary: *` are never stored. Requests with a cookie left after removing the
  tracking and Anubis cookies of `varnish_strip_cookies` and the site's `strip_cookies` (no consent
  cookies by default), or with `Authorization`, pass; tracking query parameters are removed from
  the URL. The app never gets the removed cookies and parameters, on cached pages or not: the
  parameters on every request through Varnish, the cookies on a `generic` site's `POST`s too. The
  `shopware` profile follows Shopware 6.7's own Varnish rules (variants by its context hash or
  currency, logged-in and cart states, xkey tags, ESI); `typo3` passes TYPO3's session cookies and
  takes the `X-Cache-Tags` of the response. Stale pages are served for 30 s while the app is
  healthy and up to 6 h while the site's health probe says sick (`varnish_grace_healthy`,
  `varnish_grace_sick`); microcached pages get no stale time. Only requests from nginx, which carry
  a per-host key (`/etc/varnish/noixdev-front.key`, root 0600, created once), are answered;
  anything else on the port gets 403, except one internal check of the `nginx` role, which Varnish
  answers itself. WebSocket upgrades from nginx go straight through to the app, uncached. PURGE (a
  URL, or xkey tags) and BAN (a URL regex, or an `X-Cache-Tags` regex) go straight to the port from
  the host, with Basic auth of the site's name and token or the headers `X-Noix-Site` and
  `X-Purge-Token`, and act on that site's objects only: 401 for missing or wrong credentials and
  for a site that is not listed, 400 for invalid input, 403 for a request that came through nginx
  or the WAF. A new cache config is compiled before it is loaded (the cache is kept), and one that
  does not compile fails the run before the running one is touched; listener or storage changes
  restart Varnish (the cache is lost). Refused before any change: another release, an installed
  varnish that is Ubuntu's or of another series, a front key that is not 64 hex digits, and invalid
  settings or site entries (each message names the entry). The test suite `varnish` runs once per
  release in `VARNISH_UBUNTU`.
- `nginx`: a site with `varnish: true` (default `false`) is served through the `varnish` role on
  `127.0.0.1:nginx_varnish_port` (default 6081, keep it equal to `varnish_port`); run `php`, then
  `varnish`, then `nginx` (with the WAF: `php`, `varnish`, `waf`, `nginx`). The site's access log
  gains a `cache=` field (`HIT`, `MISS`, `PASS`, `SYNTH`, `+grace` when a stale page was served,
  `-` when Varnish did not answer or the WAF refused the request). While Varnish is stopped, a
  site without the WAF is served from nginx uncached (with the WAF, point its `backend` at Varnish
  and its `backend_fallback` at `http://127.0.0.1:8931`); PURGE and BAN through nginx answer 405.
  The front key never reaches the app on the paths around Varnish, except in an `inner_extra`
  location with its own `proxy_set_header` or `fastcgi_param`, which must clear `X-Noix-Front`
  itself: an app that gets the key can fill the cache of every other site on the host. An
  `inner_extra` location without its own gets none of the `proxy_set_header` or `fastcgi_param`
  lines of `nginx_http_extra`, as the inner block sets its own.
  nginx waits `nginx_varnish_read_timeout` seconds (default 90; keep it above Varnish's backend
  timeouts) for Varnish, so a slow page gets Varnish's answer and reaches the app once. After a
  new front key, the cached sites answer 403 until the next nginx run. The run is refused before
  any change while a site has `varnish: true` and nothing answers on that port, or the front key
  is missing or not the `varnish` role's. Existing sites, and hosts without `varnish: true`, are
  unchanged.

- `mailcow` with `mailcow_anubis_url`: a mail client that asks `/Microsoft-Server-ActiveSync`
  without a password gets mailcow's `WWW-Authenticate: Basic` challenge again. mailcow 2026-11a
  answers such a request itself, and the role's handling of Anubis's challenge dropped the header,
  so a client was not asked to log in.

## 0.6.0 — 2026-11-17

- `portainer`: an agent registers itself as an environment on a Portainer server. Set
  `portainer_agent_register_url` (the server, e.g. `https://portainer.example.com`) and
  `portainer_agent_register_api_token` (an access token; the run fails before any change when it is
  empty); `portainer_agent_register_address` pins the URL's host name to an address (curl
  `--resolve`, IPv6 allowed, TLS is still verified), `portainer_agent_register_name` (default the
  inventory host name) names the environment and `portainer_agent_register_endpoint` (default the
  first `portainer_agent_bind` address, port 9001) is where the server dials the agent. The
  environment is matched by exact name: missing is created (retried while the agent starts), the
  same name with the same endpoint is left alone, and the same name with another endpoint fails
  the run naming both and changes nothing. Nothing is created in check mode. The token only lives
  in a temporary 0600 header file that curl reads and that is removed afterwards, never on a
  command line or in the output. An existing environment of another name for the same agent is
  not detected (the match is by name only). Removing or editing environments is not handled; the host needs
  curl (the `base` role installs it).
- `tailscale`: the first login gives up after `tailscale_login_timeout` seconds (default 120)
  instead of waiting forever. The run then fails with what `tailscale up` reported or, when the
  tailnet requires device approval, names the node to approve in the admin console. The auth key
  file is removed either way.
- Releases are cut by the `release` workflow (Actions tab, `bump` patch, minor or major, `dry_run`
  on by default): it checks main, CI, the signed test run and the changelog, then bumps
  `galaxy.yml` and `CHANGELOG.md`, tags `vX.Y.Z`, publishes the release, updates the README
  install example and announces it on Discord. The steps by hand stay in `CONTRIBUTING.md`.
- `nginx`: new role that installs nginx of one stable series from nginx.org (`nginx_version`, a
  quoted `major.minor` such as `"1.30"`; Ubuntu 24.04 and 26.04, any other release is refused
  before any change) and serves the sites of `nginx_sites`, the complete list: a site that leaves
  it loses its config, while its web root, logs and certificate stay. An apt pin keeps nginx in the
  series and Ubuntu's nginx packages out; the nginx.org origin joins unattended-upgrades. An
  installed nginx of another series, or Ubuntu's, is refused before any change. A site is a PHP
  site (`php_pool`, fastcgi to `/run/php/<pool>.sock`; only `php_front_controller` and
  `php_scripts` run, any other `.php` file answers 404), a proxy site (`proxy`, with WebSocket
  upgrades) or a static site; `www-data` joins each site's group, so web roots must be
  group-readable. TLS is `letsencrypt` (certbot, `nginx_acme_email`, HTTP-01 through a webroot,
  renewals reload nginx), `off`, or `{cert, key}` with OCSP stapling through `nginx_resolvers`
  (`127.0.0.53`, so other hosts than systemd-resolved ones set it). Global hardening: TLS 1.2 and
  1.3 with Mozilla's intermediate ciphers, `server_tokens off`, and a default server that closes
  the connection for an unknown host name. Per site: security headers and HSTS, 404 for dotfiles,
  `composer.json` and dumps (`hardening`), `rate_limit` zones (answer 429), `basic_auth` with an
  allowlist (`nginx_real_ip_from` for trusted proxies; the controller needs passlib), `headers`
  and `extra`. Every config change is tested with `nginx -t` before nginx reloads, and a config
  nginx rejects is put back. The noix error pages (`nginx_error_pages`, on by default, so the host
  needs Docker unless it sets `false`) answer nginx's own errors only; an app's own error pages
  pass through. A site with `anubis: true` is checked by the `anubis` role in host mode on
  `127.0.0.1:nginx_anubis_port` (keep it equal to `anubis_host_port`); a site cannot have both
  `anubis` and `basic_auth`, and 401 must not be among `nginx_error_pages_codes` while a site has
  Anubis. Deploy snippets (`user_includes`, `nginx_user_includes`, `nginx_include_user`) are not
  supported yet and are refused. `nginx_ipv6` ignores link-local addresses.
- `nginx`: a link is followed only to a file of its own owner in every part of a path, the web
  root's own path too (`disable_symlinks if_not_owner` without `from=`): a site user's link in its
  root path (a deploy's `current`) re-pointed at another site's tree is not served. A deploy's
  `current -> releases/N` works when the site user owns both; a root reached through a link of one
  owner to another owner's tree is not served, so use the real path or a link of the same owner.
- `nginx`: the global config (`nginx.conf`, the default server, the hardening) is written and
  tested with the site configs in one `nginx -t`, and put back with them when nginx rejects the
  config: a rate limit zone or an `nginx_http_extra` definition leaves in the same run as the site
  that stops using it.
- `nginx`: a Let's Encrypt certificate whose renewal config names another ACME server than
  `nginx_acme_server` is reissued from `nginx_acme_server` on the next run, so a switch from
  Let's Encrypt's staging directory to production replaces the staging certificates.
- `nginx`: hardened sites also answer 404 for compressed dumps and backups (`*.sql`, `*.bak` and
  `*.swp` with `.gz`, `.bz2`, `.xz`, `.zst`, `.zip`, `.7z`, `.lz4` or `.lzma`, in any case).
- `nginx`: a site with the user or group `www-data`, or with a privileged group (`root`, `sudo`,
  `admin`, `wheel`, `adm`, `shadow`, `disk`, `kmem`, `docker`, `lxd`, `incus-admin`, `libvirt`,
  `systemd-journal`), is refused before any change: `www-data` joins a site's group, so every
  nginx worker would get it.
- `nginx`: a failed certificate request says what each site serves until a run gets it: a site
  with a certificate keeps its TLS block, a site without one (new, or switched to `letsencrypt`)
  only its HTTP block, the ACME challenges and a redirect to HTTPS, none of its content.
- `anubis`: new mode `host` for an nginx on the host itself (the `nginx` role's sites with
  `anubis: true`): the container publishes `127.0.0.1:anubis_host_port` (8923) only and joins none
  of the other modes' networks. One mode per host.
- `php`: new role that installs PHP versions from the ondrej/php PPA (Ubuntu 24.04 only for now; any
  other release is refused before any change) and runs every pool in `php_pools` as a PHP-FPM
  master of its own (`php-fpm@<name>`, socket `/run/php/<name>.sock` without a version in it,
  owned by the pool user and `php_fpm_listen_group`). A config change reloads only that pool, a
  version change restarts only that pool. Each pool has `/php-fpm-ping` (`pong`) and
  `/php-fpm-status`. `php_pools` is the complete list: a pool that leaves it is stopped and its
  config removed; its `tmp_dir` and log stay. Versions that leave `php_versions` stay installed,
  with their `php<v>-fpm` service stopped. With `php_fpm_per_pool_service: false` (classic mode)
  the pools run in the packages' `php<v>-fpm` services instead, and switching moves every pool.
  Pool `env` values starting with `$` are refused (FPM would expand them), a changed socket owner
  or listen group restarts the pool, and a config FPM rejects never replaces a running one: it is
  tested before anything is switched. Pool `env` and `ini` values never appear in the run's output.
  A pool with group root (gid 0) and pool names longer than 64 characters are refused before any
  change. `tmp_dir` and its `session`, `upload` and `sys` dirs are created without following
  links (the three dirs as the pool user): a link in `tmp_dir` or its path stops the run, naming
  it. A run that fails after a change, for example on a typo in one version's extensions, still
  reloads or restarts the pools for what it changed before it fails. Ubuntu's `php<v>-*`
  packages are pinned to -1 and the PPA preferred, so a run that cannot reach the PPA never
  installs Ubuntu's PHP. The PPA joins
  unattended-upgrades in both modes; with one master per pool an apt hook restarts the pools of
  each version with an upgraded `php<v>-*` package (extensions too) one at a time
  (`/usr/local/sbin/php-fpm-rolling-restart`). Each restart is bounded by
  `php_fpm_restart_timeout`; a pool that does not come back stops the rolling restart (see
  `journalctl -t php-fpm-rolling-restart`) while apt still succeeds. needrestart, installed by
  default on Ubuntu servers, is told to leave the `php-fpm@` pools to that hook
  (`/etc/needrestart/conf.d/50noixdev-php-fpm.conf`) instead of restarting them all at once. In
  classic mode the package's own restart applies, needrestart's included.
- `composer`: new role that installs Composer as `/usr/local/bin/composer` from the official phar
  at an exact version (`composer_version`) checked against a pinned SHA-256 (`composer_sha256`,
  from getcomposer.org's `.sha256sum`; a wrong checksum leaves the installed Composer alone),
  Composer 1 as `/usr/local/bin/composer1` with `composer1_enabled`, and `~/.config/composer/auth.json`
  for the users in `composer_auth` (mode 0600, written as the user, content never printed). The role
  owns the whole file; `state: absent` removes it. A user listed twice, an unknown user and a
  `present` entry without `auth` are refused. It needs a `php` on the host and installs
  `ca-certificates`.
- `portainer`, `traefik`, `dashy`, `pulsix_manager`, `pulsix_worker`, `dns`, `harbor`, `listmonk`,
  `anubis` and `mailcow` check for Docker first, before they change anything: the `docker` CLI,
  the compose plugin (`docker compose version`) and a daemon that answers (`docker version`).
  Without them the run fails with "Docker is not installed or not running on <host>; run
  noixdev.infra.docker (or install Docker with the compose plugin) before <role>" and the reason,
  instead of a module error later in the role. The roles still do not depend on the `docker`
  role: Docker comes from the playbook (the `docker` role, or Docker's own packages as on a
  mailcow host). The check is the new internal role `docker_check`; it changes nothing.
- `base`: new `base_mounts` list that mounts block devices persistently through fstab, for
  example a Hetzner volume (`/dev/disk/by-id/scsi-0HC_Volume_<id>`): `src`, `path`, `fstype`
  (`ext4`, the default, or `xfs`) and `opts` (default `defaults,nofail`). A device without any
  filesystem whose first and last MiB read as zeros is formatted once; a device is never
  reformatted. Before anything changes the role fails on a missing or unreadable device, a
  different filesystem, a partition table, a device without a filesystem that is not blank,
  the device in fstab (by path, link, `UUID=` or `LABEL=`) or mounted at another path
  (Hetzner's own automount, for example), a path that is another device's mountpoint, not
  empty, a file or behind a symlink, a path with whitespace or a backslash, and repeated
  entries or devices. The host test suites use loop devices for it.
- `oh_my_zsh`: new role that installs zsh and git, checks Oh My Zsh out once at a pinned commit
  (`oh_my_zsh_version`, a full 40-character SHA; no branches, no auto-update) into the root-owned
  `oh_my_zsh_dir` (default `/usr/local/share/oh-my-zsh`, readable for everyone also under a strict
  umask) and writes a managed `~/.zshrc` for each user in `oh_my_zsh_users` (default `root`; the
  home comes from the passwd database, the cache goes to `~/.cache/oh-my-zsh`, which Oh My Zsh
  creates as the user, never into the checkout). A `~/.zshrc` that the role did not write is
  copied once to `~/.zshrc.pre-oh_my_zsh` before the role replaces it; the copy and the managed
  file are written as the user, so a symlink in the home is never followed. The `noix` theme ships
  with the role; set `oh_my_zsh_theme` to a built-in theme, or add your own with
  `oh_my_zsh_theme_content`. `~/.zshrc.local` is sourced when present and never written. Also
  `oh_my_zsh_plugins` and `oh_my_zsh_login_shell`. Before anything changes the role fails on a
  user that does not exist or has no home directory, and on a theme or plugin name with other
  characters than letters, digits, `.`, `_` and `-`. Moving the SHA moves the checkout on hosts
  that have an older one.
- `motd`: new role that writes one banner to `/etc/update-motd.d/` (`motd_filename`, default
  `05-noix-managed`): `motd_title`, `motd_lines` (printed verbatim, never executed) and, with
  `motd_sysinfo`, host name, OS, uptime, load, memory, root disk and the running containers when
  `docker.service` is active and Docker answers (a stopped daemon is never started again through
  `docker.socket`). `motd_remove_snippets` lists the snippets the role removes (Ubuntu's help
  text, Landscape and news; add the file names of banners from earlier setups to the list).
  `motd_enabled: false` removes only the managed file; after changing `motd_filename`, list the
  old name in `motd_remove_snippets`.
- `paperless`: new role that runs Paperless-ngx v3 (pinned, major 3 only) with PostgreSQL, a Valkey
  broker, Tika and Gotenberg (`paperless_tika`) and a Samba scanner share (`paperless_samba`) as one
  compose project, behind Traefik with no published HTTP port. It needs Docker Engine 25 or later
  (the webserver's health check uses `start_interval`). `paperless_hostname`, `paperless_secret_key`
  and `paperless_db_password` are required, the first admin only for a fresh install. The data lives
  in `paperless_data_dir`, which can be a `base_mounts` volume (`paperless_data_dir_mountpoint`
  fails every run unless it is a mountpoint). Only an install or an import creates the data
  subdirectories and the containers bind them without creating them, so a volume that is not mounted
  keeps the containers from starting, and a run that finds the compose file without the
  subdirectories fails in every state. More `PAPERLESS_*` settings go through `paperless_env`; the
  ones the role sets itself are refused. The share offers SMB2 or newer only
  (`paperless_samba_min_protocol`, never `NT1`), and `paperless_samba_bind` is required, with no
  `0.0.0.0` default, because Docker bypasses the host firewall. An export of an old installation is
  imported once with `paperless_import_dir` (below `paperless_data_dir/export`, made by the exact
  pinned version, into an empty installation; later runs ignore it through `imported.yml`). Before
  an update the role takes a backup in `backups/`: `paperless.dump`, a copy of `data/` and `media/`
  as hard links; the newest `paperless_dumps_keep` are kept. A failed update is rolled back, writes
  `update-failed`, which blocks that version (after a rollback that failed too, every version until
  the backup is restored by hand), and leaves `<backup>-failed`, which is never pruned; Samba starts
  only once the new version is healthy; a Samba that does not start then fails the run without a
  rollback. A failed install or import stops the stack, Samba included. Refused before any change: a
  PostgreSQL image older than 18 (older images keep the database on a volume of their own, outside
  `paperless_data_dir`), a downgrade, a PostgreSQL major other than the database's, more than one
  PostgreSQL cluster, a `paperless_db_password` that the database does not take (PostgreSQL takes
  the password only when it creates the database: set a new one in the database first, as the
  message says), a compose file that is not YAML (the parser's error, which could quote a line with
  a secret, is not shown), an import into an existing installation, of another version or of an
  export that `paperless_uid` cannot read, and a leftover `install-incomplete` marker (beside
  `imported.yml` with a message to remove only the marker). The admin password and the import
  passphrase reach the container through stdin, so they are not in the output even at `-vvv`. See
  the role's guide in the docs.
- `paperless`: Paperless counts as healthy only when it can use its database. Once the webserver
  and the database are healthy, `manage.py migrate --check` and a read of the documents run in the
  webserver container as the `paperless` user, each bounded by what is left of
  `paperless_health_timeout`, but at least 10 seconds. So an update whose new release starts healthy
  while a migration is not applied is rolled back and recorded in `update-failed`, and a run
  without changes fails, within the health timeout (at least 10 seconds for each database check),
  while the database does not answer.
- `paperless`: an update that did not finish is no longer taken for a finished one. From its first
  change until it is healthy or rolled back, an update keeps `update-in-progress` in `paperless_dir`
  (root, `0600`: the versions, the step and the backup, with copies of the compose file and the
  Samba files). A run that stopped during the backup changed nothing else: the next run removes the
  partial backup and the marker, then goes on as any run does: it updates only while
  `paperless_version` is still newer. A run that stopped after it makes every later run refuse
  before any change, naming both versions and the backup, until either
  `paperless_restore_interrupted: true` for one run restores the backup with the files from before
  the update (and ends without trying the update again; the next run does), or the marker is removed
  to keep Paperless as it is. A restore that fails writes `update-failed` as a failed rollback does.
  The variable is refused without an interrupted update, a marker that is not YAML, lacks its keys
  or cannot be read is refused, a marker beside an `install-incomplete` marker is refused naming
  both files, and a marker beside `update-failed` of the same backup (a rollback that stopped after
  it wrote that) is removed, `update-failed` deciding, once no other refusal stops the run. With the
  variable set beside an `update-failed` of the same backup, the variable itself is refused (nothing
  is left to restore); beside one of another backup, its refusal says that the variable does not
  apply while that file stands. Beside an `update-failed` of another backup (an earlier update that
  was rolled back) it is handled as without one. A rollback restored again keeps the data of the
  failed attempt in `<backup>-failed` and sets the newer ones aside in `<backup>-failed-<time>`; a
  restore stopped while it puts `data/` and `media/` back can be run again.
- `n8n`: an update that did not finish is no longer taken for a finished one. From its first change
  until it is healthy or rolled back, an update keeps `update-in-progress` in `n8n_dir` (root,
  `0600`: the versions, the step and the backup, with a copy of the compose file). A run that
  stopped during the backup changed nothing else: the next run removes the partial backup and the
  marker, then goes on as any run does: it updates only while `n8n_version` is still newer. A run
  that stopped after it makes every later run refuse before any change, naming both versions and the
  backup, until either `n8n_restore_interrupted: true` for one run restores the backup with the
  compose file from before the update (the database and the n8n home too, workers among the
  services; the run ends without trying the update again, and the next one does), or the marker is
  removed to keep n8n as it is. A restore, like a rollback, stops every container of the project
  before it restores the database, also one of a service that the compose file on disk does not
  name. A restore that fails writes `update-failed` as a failed rollback does. The variable is
  refused without an interrupted update, a marker that is not YAML, lacks its keys or cannot be read
  is refused, and a marker beside `update-failed` of the same backup (a rollback that stopped after
  it wrote that) is removed, `update-failed` deciding, once no other refusal stops the run. With the
  variable set, a refusal of an `update-failed` says that the variable does not apply while that
  file stands. Beside an `update-failed` of another backup (an earlier update that was rolled back)
  it is handled as without one. A rollback restored again keeps the home of the failed attempt in
  `<backup>-failed` and sets the newer one aside in `<backup>-failed-<time>`; a restore stopped
  while it puts the home back can be run again. No database check of its own is added: n8n's
  readiness (`/healthz/readiness`) already fails while a migration is not applied or the database
  does not answer.
- `nodejs`: new role that installs one Node.js major series from NodeSource (`nodejs_version`,
  default `"24"`) and global npm packages at exact versions (`nodejs_npm_packages`, each with
  `name` and `version`; ranges and tags are refused). A `nodejs` of another series (Ubuntu's own,
  another NodeSource series) is refused before any change: a series change is a separate step.
  Ubuntu's `nodejs` is pinned to -1, so a run that cannot reach NodeSource never installs it.
- `redis`: new role that installs Redis from packages.redis.io, pinned to `redis_version`
  (default `"8"`). Without `redis_instances` the package's `redis-server` runs on
  `redis_bind_address:6379` (`redis_password`, `redis_maxmemory`, `redis_maxmemory_policy`,
  `redis_persistence`); with it, each entry runs as `redis-server@<name>` with its own config,
  data directory and log, on a `port` or a `unixsocket` (`/run/redis-<name>/redis.sock`, group
  `redis-<name>`, `clients` added to the group). Entries are checked before any change. An
  instance without a password on a port is open to every local user: set a password or use a
  socket instance. An instance that leaves the list is stopped and disabled; its data stays. A
  `redis-server` of another series, or one that is not from packages.redis.io (Ubuntu 26.04's
  own 8, for example), is refused before any change; Ubuntu's Redis packages are pinned to -1.
- `mariadb`: new role that installs MariaDB from mariadb.org, pinned to `mariadb_version`
  (default `"11.8"`), on `mariadb_bind_address` (default `127.0.0.1`), with `mariadb_settings`,
  `mariadb_databases` and `mariadb_users`. root has no password and uses the unix socket. On
  every run each listed user gets its password and exactly its listed privileges (`_` and `%` in
  `<db>.*` are escaped); role grants and PROXY grants are not revoked, and databases and users
  that leave a list stay. A privilege the server does not know stops the run naming the user (the
  passwords are set in a task of their own, without logging). For fresh servers: another series,
  a server from Ubuntu's archive (even of the pinned series) or MySQL on the host is refused
  before any change.
- `mysql`: new role that installs MySQL Community Server from MySQL's apt repository, pinned to
  `mysql_version` (default `"8.4"`), with the same variables and rules as `mariadb`
  (`mysql_settings`, `mysql_databases`, `mysql_users`). The repository has amd64 packages only:
  other architectures are refused. The role pins Ubuntu's `mysql-*` and `libmysqlclient*`
  packages to -1 host-wide, accounts use `caching_sha2_password`, and the X protocol listens on
  the bind address too. Both addresses are written before the package is installed (its own
  config sets none), so a first run that stops early never leaves MySQL on every interface.
  Another series, a server from Ubuntu's archive or MariaDB on the host is
  refused before any change.
- `tandoor`: new role that runs Tandoor Recipes 2 (`tandoor_version`, pinned, major 2 only) and
  PostgreSQL 18 or newer as one compose project in `tandoor_dir` (default `/opt/tandoor`), behind
  Traefik with no published port. It needs Docker. `tandoor_hostname`, `tandoor_secret_key` (at
  least 32 characters) and `tandoor_db_password` are required, the first admin
  (`tandoor_admin_user`, `tandoor_admin_password`, `tandoor_admin_email`) only for a fresh install,
  which creates the admin and the admin's first space itself, so nothing is left to set up on the
  first login. Open registration is always off; users join through Tandoor's invite links, and
  `tandoor_email` (SMTP) sends invites and password resets. The data lives in `tandoor_data_dir`,
  which can be a `base_mounts` volume (`tandoor_data_dir_mountpoint` fails every run unless it is a
  mountpoint); a run that finds the compose file without its data subdirectories fails in every
  state. Two Traefik routers share `tandoor_hostname`: the pages (`tandoor_traefik_middlewares`) and
  the paths the web UI and apps call without a page, `/api/`, `/_allauth/` and, with local media,
  `/media/` (`tandoor_traefik_api_middlewares`), one priority above. They answer 401 or 403 without
  a session, so a challenge such as Anubis belongs on the pages router only.
  `tandoor_trusted_proxy_count` (default 1) is the number of proxies in front of Tandoor; the role
  adds the image's own nginx for `ALLAUTH_TRUSTED_PROXY_COUNT`, without which every visitor shares
  one login rate limit. Media go to `tandoor_data_dir/mediafiles`, or to an S3 bucket with
  `tandoor_s3` (the secret key in a `0600` file that the container reads, not in the compose file or
  `docker inspect`; a new secret key recreates the Tandoor container, not the database; the
  container carries a salted hash of the key as a label, so a run after a failed start recreates it
  too). The media mode is fixed at install: a run that switches between local media and S3 is
  refused. More settings go through `tandoor_env`; the ones the role sets itself, `DATABASE_URL` and
  `SECRET_KEY_FILE` among them, and keys without a value are refused. Before an update the role
  takes a backup in `<tandoor_data_dir>/backups/` (`tandoor.dump`, a hard-link copy of local media
  and the compose file; the S3 secret file is not in it); the newest `tandoor_dumps_keep` complete
  backups are kept, while leftover `.partial` and `-failed` directories are not pruned. A failed
  update is rolled back (`tandoor_rollback_timeout` bounds the wait for the previous version) and
  writes `update-failed`, which blocks that version; after a rollback that failed too it blocks
  every version, older ones too, until the backup is restored by hand. A failed install stops the
  stack and leaves `install-incomplete`, which makes every later run refuse. Refused before any
  change: a PostgreSQL image older than 18, a downgrade, a PostgreSQL major other than the
  database's, left-over data without a compose file, a `tandoor_db_password` that the database does
  not take (PostgreSQL takes the password only when it creates the database: set a new one in the
  database first, as the message says) and a compose file that is not YAML (the parser's error,
  which could quote a line with a secret, is not shown). The admin password reaches the container
  through stdin, so it is not in the output even at `-vvv`. See the role's guide in the docs.
- `tandoor`: Tandoor counts as healthy only when it can use its database. Once the containers are
  healthy, `manage.py migrate --check` and a read of the spaces run in the web container, each
  bounded by what is left of the health wait (`tandoor_health_timeout`, or
  `tandoor_rollback_timeout` in a rollback), but at least 10 seconds. So an update whose new
  release starts healthy while a migration is not applied is rolled back and recorded in
  `update-failed`, and a run without changes fails, within the health timeout (at least 10 seconds
  for each database check), while the database does not answer.
- `tandoor`: an update that did not finish is no longer taken for a finished one. From its first
  change until it is healthy or rolled back, an update keeps `update-in-progress` in `tandoor_dir`
  (root, `0600`: the versions, the step and the backup, with copies of the compose file and, with
  S3, the secret file). A run that stopped during the backup changed nothing else: the next run
  removes the partial backup and the marker, then goes on as any run does: it updates only while
  `tandoor_version` is still newer. A run that stopped after it makes every later run refuse before
  any change, naming both versions and the backup, until either `tandoor_restore_interrupted: true`
  for one run restores the backup with the files from before the update (and ends without trying the
  update again; the next run does), or the marker is removed to keep Tandoor as it is. A restore
  that fails writes `update-failed` as a failed rollback does. The variable is refused without an
  interrupted update, a marker that is not YAML, lacks its keys or cannot be read is refused, and a
  marker beside `update-failed` of the same backup (a rollback that stopped after it wrote that) is
  removed, `update-failed` deciding, once no other refusal stops the run. With the variable set, a
  refusal of an `update-failed` says that the variable does not apply while that file stands. Beside
  an `update-failed` of another backup (an earlier update that was rolled back) it is handled as
  without one. A rollback restored again keeps the media of the failed attempt in `<backup>-failed`
  and sets the newer ones aside in `<backup>-failed-<time>`; a restore stopped while it puts the
  media back can be run again.
- `n8n`: new role that runs n8n 2 (`n8n_version`, pinned, major 2 and 2.17.0 or newer) and
  PostgreSQL 18 or newer as one compose project in `n8n_dir` (default `/opt/n8n`), behind Traefik
  with no published port. It needs Docker. `n8n_hostname`, `n8n_encryption_key`, `n8n_db_password`
  and the owner (`n8n_owner_email`, `n8n_owner_first_name`, `n8n_owner_last_name`,
  `n8n_owner_password`) are required on every run. The owner comes from the variables, which are
  the source of truth: n8n applies them on every start and locks the owner in the UI, and the
  password is rotated by changing `n8n_owner_password`. The bcrypt hash is computed in the n8n
  image on the target, with the password and the key on stdin. The installation keeps the
  encryption key it was made with: its sha256 is written to `encryption-key.sha256` and a different
  key, or a missing fingerprint file on an existing installation, is refused; back the key up,
  without it the credentials are lost. `n8n_workers` (default 0) switches between n8n's normal mode
  and queue mode: Valkey without data on disk and one compose service per worker, which start once
  the main instance is healthy; switching is a reconfigure and executions that run at that moment
  are lost, and community nodes installed from the UI are not on the workers
  (`N8N_REINSTALL_MISSING_PACKAGES` in `n8n_env`). Two Traefik routers share `n8n_hostname`: the UI
  (the editor, `/rest/` and everything else, `n8n_traefik_middlewares`) and the public endpoints
  (`/webhook/`, `/webhook-test/`, `/webhook-waiting/`, `/form/`, `/form-test/`, `/form-waiting/`,
  `/mcp/`, `/mcp-test/` and, with `n8n_traefik_public_api`, `/api/v1/`;
  `n8n_traefik_webhook_middlewares`), one priority above. The data lives in `n8n_data_dir`
  (`postgres`, `home`, `files`), which can be a `base_mounts` volume (`n8n_data_dir_mountpoint`
  fails every run unless it is a mountpoint); a run that finds the compose file without its data
  subdirectories fails in every state, before any other refusal. More settings go through
  `n8n_env`; the ones the role sets itself, and every `DB_`, `QUEUE_`, `N8N_INSTANCE_OWNER_` and
  `N8N_ENDPOINT_` key, are refused, and so is a key without a value; `N8N_PROXY_HOPS` defaults to 1.
  `N8N_RESTRICT_FILE_ACCESS_TO` defaults to `/files`, so the Read/Write Files from Disk nodes use the
  files directory in `n8n_data_dir` (n8n's own default is inside the container and lost on a recreate).
  `N8N_GRACEFUL_SHUTDOWN_TIMEOUT` (30 seconds, set by the role) lets running executions finish on a
  stop and the containers get 15 seconds more before Docker kills them, so a stop can take about 45
  seconds and an update in queue mode waits for two health phases. Health is n8n's readiness, which
  touches the database. An update takes a backup in `<n8n_data_dir>/backups/` (`n8n.dump` read back
  in full, a copy of the n8n home and the compose file; the newest `n8n_dumps_keep` complete ones
  are kept, `.partial` and `-failed` directories are never pruned) and rolls back when the new
  version is not healthy (`n8n_rollback_timeout` bounds the wait for the previous version); the
  failed version is then recorded in `update-failed` and not tried again, and after a rollback that
  failed too the marker blocks every version until the backup is restored by hand. A failed install
  stops the stack and leaves `install-incomplete`, which makes every later run refuse. A changed
  `n8n_db_password` is checked against the database and refused with the `ALTER USER` step when it
  does not take it (PostgreSQL takes the password only when it creates the database). Also refused
  before any change: a PostgreSQL image older than 18, a downgrade, a PostgreSQL major other than
  the database's and a compose file that is not YAML (the parser's error, which could quote a line
  with a secret, is not shown). The encryption key, the database password and the owner's password
  reach containers only through the `0600` compose file or stdin, so they are not in the output
  even at `-vvv`. See the role's guide in the docs.

## 0.5.0 — 2026-11-14

- `error_pages_export`: new internal role, used by `cloudpanel` and `mailcow`, that exports the noix
  error pages to static files. `cloudpanel` behaves as before: same files, same export script.
- `dns`: a `dns_records` entry has either `addresses` or the new `tailscale_peer` (exactly one;
  both or neither fails before anything changes). `tailscale_peer` is a node's host name as in
  `tailscale status --json` (`Peer[*].HostName`, matched case-insensitively; the DNS host itself,
  `Self`, can be named too); the name then answers that node's Tailscale IPv4 and IPv6 addresses.
  The tailnet is read once per run, and only when an entry uses `tailscale_peer` (needs the
  `tailscale` CLI on the DNS host; without it the run fails naming the entries). A peer that is
  not on the tailnet yet gives a warning and no record, so the run stays green (also on a tailnet
  without peers, `"Peer": null`, and for a node without addresses, `"TailscaleIPs": null`); a host
  name shared by two nodes fails the run instead of picking one.
- `listmonk`: new role that runs listmonk (`listmonk_version`, default `v6.2.0`) and PostgreSQL
  (`listmonk_postgres_image`, default `postgres:17`) as one compose project in `listmonk_dir`
  (default `/opt/listmonk/listmonk-app`; its basename is the project name), with the containers
  `<listmonk_name>_db` and `<listmonk_name>_app` (default `listmonk_app`), the data in
  `data/postgresql/data` and `data/listmonk/uploads`, and listmonk on `listmonk_bind:listmonk_port`
  (default `127.0.0.1:9000`). The compose file `docker-compose.yaml` (mode `0600`) holds
  `listmonk_db_password`, which is required; the first admin (`listmonk_admin_user`,
  `listmonk_admin_password`) is needed for a fresh install only and is passed to listmonk's
  `--install` without being written to the host. Each run reads the host and picks one state:
  *install* (no compose file and no containers; refused over an existing database),
  *reconfigure* (the running version equals the pin but the compose file or the database password
  differs), *noop* (nothing differs) or *update* (a newer pin). The running version comes from
  the app image's tag when it is `vX.Y.Z` and from the listmonk binary otherwise (such as
  `latest`); a pin lower than the running version is refused before anything changes. A *noop*
  run pulls, starts and restarts nothing, but fails when the app container is not running or
  listmonk does not answer `/health` within `listmonk_health_timeout` seconds. Before it checks
  the database password the role waits up to `listmonk_health_timeout` seconds for a database
  that is still starting (after a reboot); only an authentication failure counts as a wrong
  password.
- `listmonk`: takes over an existing installation in this layout in place (such as one with the
  image tag `latest` and the database password `listmonk`). Before it changes anything it checks
  the compose file, the project, the container names and the data directories, and refuses with
  the expected and the found layout when they differ; it also refuses a database that takes
  neither `listmonk_db_password` nor `listmonk_db_password_old` (default `listmonk`). A
  reconfigure dumps the database first (`pg_dump -Fc`, read back in full, to
  `backups/<UTC time>-<version>.dump`, never overwriting one, the newest `listmonk_dumps_keep`
  kept), sets `listmonk_db_password` when the database still uses the old one, writes the compose
  file, recreates what changed and waits up to `listmonk_health_timeout` seconds for `/health`.
  When any of that fails it puts the previous compose file (mode `0600`) and password back,
  recreates the database empty and loads the dump into it (so tables a newer listmonk added do not
  survive or block the restore), starts listmonk again and fails the run saying that it restored
  the installation, or naming the dump to restore by hand.
- `listmonk`: updates to a newer `listmonk_version`. A failed pull of the new image changes
  nothing. Then the role dumps the database (as above, the dump named after the running
  version), stops listmonk, sets `listmonk_db_password` when the database still uses
  `listmonk_db_password_old` (an old installation updated on its first run), runs the new
  release's `listmonk --upgrade --yes` against the database, writes the compose file with the new
  version, starts listmonk and waits up to `listmonk_health_timeout` seconds for `/health`. Any
  failure after the dump rolls back: the previous compose file, database password and the dump
  (as for a reconfigure), and the run fails with "update to X failed, rolled back to Y", or
  naming the dump to restore by hand when the rollback fails too. The compose file names the new
  version only from the upgrade until a rollback, so a later `docker compose up -d` starts the
  version that works.
- `listmonk`: a failed update writes `update-failed` in `listmonk_dir` (`failed_version`,
  `rolled_back_to`, `dump`, `time`). While it names the pinned version, every run fails before
  changing anything and says how to clear it (remove the file, or pin another version); the
  first successful run with another version removes it.
- `listmonk`: an update waits while a campaign is sending (status `running`): the run stays
  green with a warning and counts the postponed runs per version in `update-postponed` in
  `listmonk_dir`; the run that reaches `listmonk_postpone_limit` (default 3) in a row fails. Like
  a *noop* run, a postponed run starts and restarts nothing, but fails when the app container is
  not running or listmonk does not answer `/health`. A run that goes ahead with the update
  removes the count, and so does any other successful run.
- `mailcow`: new role for mailcow: dockerized in `mailcow_dir` (default `/opt/mailcow-dockerized`,
  compose project `mailcow_project`, default `mailcowdockerized`). An existing clone with
  `mailcow.conf` is taken over in place (same directory, project, volumes and `mailcow.conf`,
  which the role never changes); without `mailcow.conf` the role clones `mailcow_git_repo`
  (branch `master`), writes `mailcow.conf` with mailcow's `generate_config.sh`
  (`mailcow_hostname`, `mailcow_timezone`, both required for an install only), sets
  `mailcow_install_settings` (such as `SKIP_CLAMD: "y"`) on top, starts mailcow and warns that
  the default admin password must be changed. Before anything changes it checks Docker 24+ with
  Compose v2, that the clone is on `master` (another branch, a tag or a detached HEAD is
  refused, never switched), that no merge conflict is left from an earlier update, that
  `COMPOSE_PROJECT_NAME` is `mailcow_project`, that `mailcow_backup_dir` (required; it may be a
  symbolic link to the backup disk) and `mailcow_dir` are not nested (compared with symbolic links
  resolved), and that the backups are on another file system (device) than `/`, `mailcow_dir` and
  Docker's root directory (`mailcow_backup_require_mount`, default true).
- `mailcow`: latest stable release, no pin: every run (`mailcow_update`, default true) runs
  `update.sh --check` (0: due, 3: none; any other exit, such as GitHub out of reach, updates
  nothing and fails the run after the health and backup checks, together with their errors). When
  a release is due: a full backup first (no backup, no update), then `update.sh --force` (at most
  two hours; an `update.sh` that runs longer is stopped and fails the run naming the backup); an
  `update.sh` that updated itself or its `_modules` and
  asks to be started again is started once more (for the check and for the update). Files
  `update.sh` left unmerged fail the run naming them, with the tree left as `update.sh` left it;
  local changes its merge (`-Xtheirs`) replaced with the release's version are reported by name
  (found with `git merge-tree`, kept in the "Before update" commit). After every run a health check (`mailcow_health_timeout`, default 300 seconds):
  every compose service running and healthy, the UI over HTTPS (200 for `MAILCOW_HOSTNAME`), the
  SMTP banner, IMAP over TLS and `/rc/` when Roundcube is integrated (`data/web/rc/index.php` or
  `data/web/rc/public_html/index.php`). A failure names the step and, after an update, the backup
  to restore from; the role never rolls back. The marker `/var/lib/noix-mailcow/update-failed`
  (`backup`, `time`, `failed_step`) is written before `update.sh --force` runs (a marker that
  cannot be written, such as on a full disk, fails the run before the update), rewritten with the
  failed step when the update fails (update.sh failing or running out of time, a file left
  unmerged, or mailcow unhealthy afterwards) and removed once the health check after the update
  passed, so a run that stops during the update (a lost connection, a stopped worker) leaves it
  too. While it exists every run fails at once without changes, naming it, and `mailcow-backup`
  never prunes the backup it names; remove it after fixing mailcow.
  Facts: `mailcow_updated`, `mailcow_last_backup`, and `mailcow_update_backup` (the folder of
  the backup before the update, taken at most once per run by `tasks/update_backup.yml`).
- `mailcow`: backups with `/usr/local/sbin/mailcow-backup [--reason daily|update]` (mailcow's
  `backup_and_restore.sh backup all` into `mailcow_backup_dir`), daily from
  `mailcow-backup.timer` at `mailcow_backup_time` (default `06:25`) and before every update. One
  at a time (`flock` on `/run/lock/mailcow-backup.lock`; a second one waits); a daily backup is
  skipped when one succeeded less than `mailcow_backup_skip_hours` (default 12, at least 1) ago.
  Backup folders (`mailcow-YYYY-MM-DD-HH-MM-SS` only) older than `mailcow_backup_keep_days`
  (default 3) are removed, never the last successful backup, the newest complete folder or the
  failed update's backup; with a backup on record before the backup (so the space check counts
  the room), otherwise only after this backup succeeded. The free space must be at least 1.2
  times the newest backup. A backup counts only with
  exit 0, every archive present and not empty and both mariabackup steps completed; it gets
  `extra-files.tar.gz` (Roundcube's `data/web/rc`, own nginx `*.custom`/`*.conf`, Dovecot's
  `extra.conf`, `docker-compose.override.yml`, `mailcow.conf`, `vars.local.inc.php`) and is
  recorded in `/var/lib/noix-mailcow/last-backup`; a failed or stopped one's folder is removed and
  the error goes to stderr (the journal). `tar` reporting files changed while it read them is a
  warning, not a failure. The script's own files (`extra-files.tar.gz`, `last-backup`,
  `backup.log`) are mode `0600`. A run without an update fails when the last successful backup is
  older than `mailcow_backup_max_age_hours` (default 26); with none recorded it makes the first.
  The backup cron script from mailcow's documentation (`/etc/cron.daily/mailcow-backup`) is
  removed; one with other content, and other cron jobs running `backup_and_restore.sh`, are
  reported and kept.
- `mailcow`: `/admin` and `/rspamd/` only from `mailcow_admin_allow` (CIDRs, IPv4 and IPv6;
  default `[]` switches the restriction off), 403 for everyone else; the match ignores case and
  takes any first path segment that starts with `admin` or `rspamd` followed by something other
  than a letter, digit, `-` or `_` (`/Admin/`, `/admin;x`); the decision uses the address that
  connected to nginx (`$realip_remote_addr`), so a forged `X-Forwarded-For` does not count.
  `mailcow_admin_allow` with `0.0.0.0/0`, `::/0` or an entry that overlaps mailcow's own network
  (`IPV4_NETWORK`/`IPV6_NETWORK` of `mailcow.conf`, default `172.22.1.0/24` and
  `fd4d:6169:6c63:6f77::/64`), where proxied clients come from, is refused before anything
  changes, and so is an entry that does not parse as a network (such as leading zeros,
  `000.0.0.0/0`, which nginx would read as every address).
  Everything else (`/domainadmin`, `/`, `/SOGo`, the API, DAV, ActiveSync, Autodiscover, ACME)
  stays open. Clients that Docker's userland proxy carries (IPv6 with `ENABLE_IPV6=false`, the
  loopback) appear as mailcow's bridge and are refused. noix error pages
  (`mailcow_error_pages_enabled`, default true; `mailcow_error_pages_image`, `_theme`, `_env`,
  `_codes`, default `[502, 504, 413, 414, 403]`) for the errors nginx generates itself, exported
  with `error_pages_export` to `data/conf/nginx/noix-error-pages` (listed in `.git/info/exclude`).
  The role's files are `data/conf/nginx/noix.conf` and `site.noix.custom` (git-ignored by
  mailcow, kept by `update.sh`), written before the update; `nginx -t` runs in `nginx-mailcow`
  before it is restarted (only when a file changed), and a configuration nginx rejects is put
  back from copies kept outside the clone (`/var/lib/noix-mailcow/nginx-previous`). A restart
  that is due is flagged (`/var/lib/noix-mailcow/nginx-restart-pending`) before the files change,
  so the next run makes it when a run stopped before restarting `nginx-mailcow`.
- `mailcow`: Anubis in front of mailcow's web UI with `mailcow_anubis_url` (default `""`, off;
  such as `http://noixdev-anubis:8923`, http with a host and an optional port, no path), with
  the `anubis` role in nginx mode run first. Before anything changes the role refuses a missing
  `mailcow_anubis_network` (default `noixdev-anubis`, the `anubis` role's `anubis_nginx_network`),
  401 in `mailcow_error_pages_codes`, and a `docker-compose.override.yml` it did not write. It
  writes `docker-compose.override.yml` (marker line; git-ignored by mailcow, in its backups) that
  puts only `nginx-mailcow` on that network, so `update.sh` and `docker compose down`/`up` keep it
  there and mailcow's own network never carries a foreign container (which would stop
  `docker compose up` whenever mailcow's network must be recreated, such as when `update.sh`
  switches `ENABLE_IPV6`); `nginx-mailcow` is recreated when the file changes. It then checks
  from inside `nginx-mailcow` that Anubis answers, and fails naming it otherwise, before it
  changes mailcow's nginx. `site.noix.custom` checks every request of mailcow's server blocks
  (`auth_request` to Anubis's check with `X-Original-Uri` and `X-Forwarded-Uri` from
  `$request_uri` and `X-Real-IP` from `$realip_remote_addr`, the address that connected, as for
  the admin restriction, whatever the client sent; the name resolves per request through
  Docker's DNS, so `nginx -t` and nginx's start do not need Anubis). A browser without Anubis's
  cookie gets Anubis's challenge page (401) at the URL it asked for (Anubis renders it for the
  request as a GET), so once solved it goes back there with the whole query;
  `/.within.website/` goes to Anubis unchecked and unrestricted. IP rules (such as the admins'
  networks) therefore never match an address claimed with `X-Forwarded-For`; not for a mailcow
  behind a reverse proxy. `/SOGo` and
  `/Microsoft-Server-ActiveSync`, which have an `auth_request` of their own, are checked in
  mailcow's own SOGo auth check on its internal listener `127.0.0.1:65510` with the original URI
  and address mailcow passes there (its `$remote_addr`, so a request whose address nginx took
  from `X-Forwarded-For` gets 403 on those two paths); a challenge goes back from there marked, so a wrong SOGo or
  ActiveSync password stays a plain 401 (a warning when a mailcow release no longer uses that
  listener). The 403 of the admin restriction and mailcow's own redirects come first; the noix
  error pages are never checked. While Anubis is down every checked request answers 500 (fails
  closed), also the paths the policy ALLOWs; the health check then names Anubis. The role's
  defaults show the `anubis_policy_allow` rules for mailcow's mail clients (ActiveSync, DAV,
  Autodiscover and Thunderbird's autoconfig, ignoring case where mailcow does, the API, ACME,
  MTA-STS). Removing `mailcow_anubis_url` removes the Anubis lines and the role's override: the
  nginx files without Anubis are tested and `nginx-mailcow` restarted first, then the override
  goes and `nginx-mailcow` is recreated off Anubis's network, so no request answers 500 meanwhile.
  `nginx-mailcow` is recreated whenever its networks differ from what the override says (read
  from the container), so a recreate that failed or a run that stopped is made up by the next
  run. `mailcow_anubis_url` is refused with `NGINX_USE_PROXY_PROTOCOL` or `TRUSTED_PROXIES` set in
  `mailcow.conf` (before the install: in `mailcow_install_settings`, which an installed mailcow
  no longer reads): behind a reverse proxy every client would share
  the proxy's address and `/SOGo` and ActiveSync would answer 403; a proxy that `mailcow.conf`
  does not name cannot be detected. The challenge page and nginx's own 401s carry mailcow's
  security headers (HSTS, `X-Frame-Options`, `nosniff`, `Referrer-Policy` and the rest), repeated
  in the role's 401 location. The check that `nginx-mailcow` reaches Anubis takes any answer of
  Anubis's policy (also 401 or 403) as reachable.
- `mailcow`: keeps an integrated Roundcube (`data/web/rc`, as mailcow's guide installs it) on the
  newest release of its series (`mailcow_roundcube_update`, default true; nothing happens without
  `data/web/rc/index.php` or `data/web/rc/public_html/index.php`). After mailcow's update and its
  health check, and with the same backup
  (one per run), the release's `-complete.tar.gz` is downloaded, must match the SHA-256 digest
  GitHub publishes for that release asset (a mismatch or a missing digest fails before anything is
  installed), and `bin/installto.sh` and `composer update --no-dev -o` run in `php-fpm-mailcow`
  (rsync is added to the running container first, Alpine's PHP image has none), which is restarted;
  then the health check, with `/rc/`, runs again. A newer series (1.8 for 1.7) is only reported.
  A release whose `composer.json` asks for a newer PHP than `php-fpm-mailcow` runs is skipped with
  a warning naming both versions (no backup, no change; a constraint the role cannot read is
  reported and does not block). The marker of a failed update is written before the install and
  removed once the health check with `/rc/` passed; a failed install step or a `/rc/` that does
  not answer fails the run naming the step and the backup. A failure before the install (the
  release list, GitHub's rate limit, the download or its checksum) changes nothing and fails the
  run after the backup checks. Roundcube's config and nginx snippet are never changed.
  `mailcow_roundcube_api_url` (GitHub's API) is for tests and mirrors; it and the download URLs
  must be https unless `mailcow_roundcube_allow_insecure_mirror` (test-only, default false) is
  true. Fact: `mailcow_roundcube_updated`.
- `anubis`: new role that runs one Anubis container (`anubis_image`, default
  `ghcr.io/techarohq/anubis:v1.28.2`; compose project `anubis` in `anubis_dir`, default
  `/opt/anubis`; service and container `noixdev-anubis`, its only DNS name on its networks, at
  `http://noixdev-anubis:8923`) that protects web apps with a proof-of-work challenge.
  `anubis_mode` `traefik` (default) joins `anubis_traefik_network` (default `traefik_network`,
  else `proxy`) and writes `anubis.yml` to Traefik's file provider directory
  `anubis_traefik_dynamic_dir` (default `traefik_dir` with `/dynamic`, else
  `/opt/traefik/dynamic`; it must exist, and the traefik role leaves the file alone): the
  middleware `anubis@file` to add to a router's or an entrypoint's `middlewares` (one name for
  the chain `anubis-strip` (deletes a client-sent `X-Original-Uri` and `X-Forwarded-Uri`, which
  would let a client pick the path Anubis checks), `anubis-challenge` (`errors`: Anubis's 401
  becomes the challenge page for the original URL) and `anubis-check` (`forwardAuth` with
  `trustForwardHeader`)), and a router `anubis-<entrypoint>` for `PathPrefix(/.within.website/)`
  at priority `100000` on each of `anubis_traefik_entrypoints` (required in this mode, each one
  of `traefik_entrypoints` when that is set; the routers have no `tls` section, so TLS is set at
  entrypoint level, as the traefik role does). One instance serves any number of hosts on any
  number of domains; the cookie is set per host, so each host name is solved once. On an
  entrypoint it works behind the traefik role's error pages middlewares. Anubis's cookies are
  `Secure`: protect TLS entrypoints only, or set `COOKIE_SECURE` through `anubis_env`.
  `anubis_mode: nginx` (for nginx `auth_request`) joins its own network `anubis_nginx_network`
  (default `noixdev-anubis`), which the role creates as an internal bridge network when it is
  missing (an existing one that is not internal is refused): it never becomes the gateway of the
  nginx container that joins it, and Anubis has no internet access there. Every member reaches
  the nginx container's listeners on it (internal ones included) and Anubis never connects to
  nginx, so only containers trusted like the nginx container may join it. `anubis_networks`
  (default `[]`) names further existing networks to join. nginx mode writes no Traefik objects
  and removes an `anubis.yml` only when it carries the role's marker line (one written by
  traefik mode); a file of that name from elsewhere stays. A host runs one mode: Traefik routers
  and an nginx cannot share its Anubis.
- `anubis`: a limitation of traefik mode: `anubis-challenge` turns every 401 from behind
  `anubis@file` into the challenge page, the 401s of the backend and of the router's own
  middlewares (such as `basicAuth`) included, also on paths the policy ALLOWs and for clients
  Anubis lets through. The client gets Anubis's answer with status 401 (a browser the challenge
  page, a client Anubis lets pass such as `curl` a short page pointing back at the same URL),
  without the backend's `WWW-Authenticate` and body. Routers whose legitimate clients get a 401 (container registries, Basic auth, token
  APIs, SPAs that answer 401) must therefore not use `anubis@file`, and entrypoint mode suits only
  entrypoints that carry no such router. nginx mode is not affected: upstream 401s pass through.
  A redirect mode with its own Anubis host (Anubis's `PUBLIC_URL` setup) would avoid this; it is
  not part of the role yet.
- `anubis`: `anubis_redirect_domains` (host names with at least one dot, `*.example.com` for
  subdomains, a host on another port than 80/443 with its port; a bare `*` or `*.*` is refused)
  is required in both modes: without it Anubis would redirect a solved challenge to any host.
  The policy (`policy.yaml`) is Anubis's own asset and pass-challenge paths, then
  `anubis_policy_allow` (Anubis bot rules, such as ALLOW rules for API and sync paths), then
  Anubis's default bot list, with `status_codes` CHALLENGE 200 and DENY 403. Unlike Anubis's
  graded default thresholds (metarefresh for weight 1-9, difficulty 2 for browsers), there is
  one tier: weight 0 or less passes (curl), anything above (browsers) gets the proof of work at
  `anubis_difficulty` (default `4`); an empty User-Agent is denied (403), as in Anubis's default
  policy. `anubis_impressum` sets Anubis's imprint block. The signing key (`ed25519.key`, mode
  `0600`) is generated once on the host, or written from `anubis_private_key` (64 hex digits,
  never logged), so cookies survive restarts and recreates. `anubis_env` adds container
  environment but cannot set `BIND`, `METRICS_BIND`, `TARGET`, `PUBLIC_URL`, `REDIRECT_DOMAINS`,
  `DIFFICULTY`, `ED25519_PRIVATE_KEY_HEX(_FILE)` or `HS512_SECRET` (names without `=` or
  whitespace, values without line breaks); its values are in `compose.yaml` (mode `0600`) and
  reach the check container through a `0600` env file, never a command line or the log, and a
  secret among them belongs in a vault. `anubis_cpus` and `anubis_memory` limit the container
  (read-only, no capabilities, no published port).
- `anubis`: new settings (policy, `anubis_env`, image or given key) are rendered to
  `anubis_dir/staged/` and first run in a throwaway container (`noixdev-anubis-check`, no
  network); only when its health check answers within `anubis_health_timeout` seconds (default
  `60`) do they replace the running Anubis's files and container. Otherwise the run fails with
  "Anubis is not healthy with the new settings" and Anubis's log, and the running Anubis, its
  files and `anubis.yml` stay as they were. Every run then waits for the container's health
  check (`/healthz` on the metrics port) and fails with "Anubis is not healthy" otherwise; a
  stopped container is started again. `anubis.yml` is written only once Anubis is healthy, so a
  failed first install leaves routers that name `anubis@file` without the middleware (404).
  While Anubis is down, every router that uses `anubis@file` answers 500 (fails closed), also
  behind error pages that replace only 502-504; Anubis's own `/.within.website/` paths answer
  500 on an entrypoint with `anubis@file` and 502 where only single routers use it. A given key
  is staged only when it differs from the running one (compared by checksum) and the staged copy
  is removed once it is in place, or after a failed check. The container carries the SHA-256 of
  `policy.yaml` and of the key file as labels (`noixdev.infra.anubis.policy-sha256`,
  `noixdev.infra.anubis.key-sha256`; never the key), so a run that stopped after putting new
  files in place is finished by the next one, which recreates the container.
- `crowdsec`: reports what the role did not install or write, with a warning that never counts as
  a change; nothing is deleted. Reported are collections that `crowdsec_collections` does not list
  (the dependencies of listed collections, and of the reported ones, are not), sources in
  `/etc/crowdsec/acquis.yaml` and files in `/etc/crowdsec/acquis.d/` other than `noixdev-*.yaml`.
  The package's `setup.*.yaml` are still removed (`crowdsec_remove_setup_acquisitions`).
- `fail2ban`: warns about files in `/etc/fail2ban/jail.d/` that neither the role
  (`50-noixdev.local`) nor the fail2ban package wrote, and keeps them.
- `dashy`: new role that runs the Dashy start page (`dashy_image` and `dashy_version`, default
  `4.9.0`) behind Traefik on `dashy_host` (`dashy_traefik_network`, `dashy_traefik_entrypoint`),
  publishing no host port. `dashy_config` holds the whole config (`pageInfo`, `appConfig`,
  `sections`); the role renders it to `dashy_dir/conf.yml`, mounted read-only, and sets
  `appConfig.preventWriteToDisk`, `preventLocalSave` and `disableConfiguration` to `true` so the page
  cannot be edited in the browser. A changed config recreates only Dashy; an empty `sections` list
  is refused before the host is touched. `dashy_dns` sets the container's DNS servers so status
  checks resolve internal names; `dashy_cpus` and `dashy_memory` limit the container.
- `harbor`: new role that installs Harbor (`harbor_version`, default `v2.15.4`) from its online
  installer, kept per version under `harbor_dir/installer/` (`harbor_installer_url` and
  `harbor_installer_checksum` override the GitHub release download and its md5 check). It renders
  `harbor.yml` (mode `0600`) from `harbor_hostname`, `harbor_external_url`,
  `harbor_admin_password`, `harbor_db_password`, `harbor_data_dir`, `harbor_storage`
  (`filesystem` or `s3` with `harbor_s3`), `harbor_trivy`, `harbor_log_dir` and
  `harbor_log_level`, runs `prepare` only when that file or the Trivy choice changed, and waits
  up to `harbor_wait_timeout` seconds until every service is healthy. Harbor's nginx publishes no
  host port: a compose override joins it to `harbor_traefik_network` with a router for
  `harbor_hostname` on `harbor_traefik_entrypoints` at `harbor_traefik_priority` (default `100`,
  above the error pages routes). The installed version is recorded in
  `harbor_dir/installed-version`; an older `harbor_version` is refused, and so is a run without
  that record over an existing database in `harbor_data_dir/database`. Before `v2.16.0`, whose
  images exist for amd64 only, the role refuses a platform other than amd64 (the host
  architecture, or `DOCKER_DEFAULT_PLATFORM` when it is set) before it changes anything, unless
  `harbor_installer_url` is set.
- `harbor`: a newer `harbor_version` upgrades Harbor. The role fetches the new installer first (a
  failed download leaves Harbor running), writes the marker `harbor_dir/upgrade-failed` (`from`,
  `to`, `backup`, `backup_complete`, `time`), stops every service except the database, takes a
  verified backup into a timestamped directory under `harbor_backup_dir`, stops the database and
  prepares and starts the new version. After success it removes the marker and keeps the newest
  `harbor_backups_keep` backups. On a failure Harbor stays stopped, the marker stays and the run
  fails with the `harbor-restore` command for the backup (or, when the backup did not complete, the
  steps to retry); while the marker exists every run fails at once and changes nothing.
- `harbor`: host scripts `/usr/local/sbin/harbor-backup [<dir>]` and `/usr/local/sbin/harbor-restore
  <dir>` (root, mode `0750`). `harbor-backup` writes one `pg_dump -Fc` file per Harbor database
  (`registry.dump`, read back in full to verify it), a copy of Harbor's `secret` directory (with its
  modes in `secret.modes`), `harbor.yml` and `version` into a new `0700` directory (files `0600`,
  directories `0700`); without an argument it replaces `harbor_backup_dir/latest` only once the
  backup is complete. It fails when `harbor-db` is not running, and without an argument also while
  `harbor_dir/upgrade-failed` exists (an upgrade is running or failed). `harbor-restore` refuses a
  backup of another version than the installed one; it stops Harbor except the database, moves
  clusters the database does not run on (left by a newer PostgreSQL) to
  `harbor_data_dir/database-stale-*`, drops and reloads the databases, restores `secret`, moves the
  Redis data (caches and job queue) aside, runs `prepare` with the role's `harbor.yml`, starts
  Harbor, waits until it is healthy and removes the `upgrade-failed` marker that names this backup.
- `traefik`: entrypoints accept `responding_timeouts` with the optional keys `read`, `write` and
  `idle` (Traefik durations such as `600s`, `0s` for no limit). They render as
  `transport.respondingTimeouts` of that entrypoint only; other entrypoints keep Traefik's
  defaults. `read` limits reading a request, so large uploads (pushes) need a long one; `write`
  limits writing a response, so large downloads (pulls) need a long one or `0s`.
- `portainer`: `portainer_admin_password` (server only, at least 12 characters) makes Portainer
  create the user `admin` with that password on a start without an admin, through
  `--admin-password-file`, so the five-minute setup window no longer applies. The role keeps the
  password in a file with mode `0600` and recreates the container when it changes. Portainer
  ignores it once an admin exists, so changing it later does not change the password.
- `cloudpanel`: new role for CloudPanel CE v2 on Ubuntu 24.04 (any other release is refused
  before the host is changed). Where CloudPanel is not installed (no `clpctl`), it checks that
  SSH runs on port 22 (the installer's firewall opens only 22), downloads the official installer
  (`cloudpanel_installer_url`), verifies it against `cloudpanel_installer_sha256`, runs it with
  `cloudpanel_db_engine` (default `MARIADB_11.4`) and `cloudpanel_swap`, and removes it right
  after the run. It never runs the installer where CloudPanel exists or has left traces
  (`/home/clp`, or any dpkg state of `cloudpanel`), and refuses a `cloudpanel` package that is
  not fully installed. With `cloudpanel_admin_user`,
  `cloudpanel_admin_email` and `cloudpanel_admin_password` it creates the first admin with
  `clpctl user:add` on the fresh install; without them the owner finishes CloudPanel's first-visit
  setup. Sets the fact `cloudpanel_installed`.
- `cloudpanel`: every run (`cloudpanel_update`) runs `clp-update` (changed when the CloudPanel
  version changed) and then upgrades all packages with `apt-get dist-upgrade`, keeping changed
  config files and without autoremove. A simulated upgrade runs first: if it would remove or
  downgrade packages, the run fails and names them before anything is upgraded. When
  `/var/run/reboot-required` exists after the updates it reboots (`cloudpanel_reboot`,
  `cloudpanel_reboot_timeout`, `cloudpanel_reboot_boot_time_command`) and waits until nginx,
  PHP-FPM, the database and CloudPanel are all active; a required reboot that is not taken is a
  warning and the fact `cloudpanel_reboot_pending`. The handlers of the roles before it run right
  after it has listed the running compose projects; after a reboot, a Docker package upgrade or
  a restart of Docker it runs `docker compose up -d --no-recreate` for each of them
  (`cloudpanel_compose_reconcile`), skipping with a warning projects whose compose files are
  missing and hosts without the compose plugin. Then it requests `cloudpanel_health_urls` and the
  UI at `https://<cloudpanel_ui_host>:8443` (`cloudpanel_ui_check`) from the Ansible controller;
  a 5xx or no answer within `cloudpanel_health_timeout` seconds per URL (requests of at most 10
  seconds, 5 seconds apart) fails the run. Every failure names its step; nothing is rolled back.
  A failure from the updates on still runs the health check and adds its result to the message.
  A run on an up-to-date server changes nothing.
- `cloudpanel`: noix error pages in CloudPanel's nginx (`cloudpanel_error_pages_enabled`, default
  `true`). The role exports the pages of `cloudpanel_error_pages_image` (default
  `noixdev/error-pages:1.0.0`) once with Docker to static files in `cloudpanel_error_pages_dir`
  (default `/var/www/noix-error-pages`), in theme `cloudpanel_error_pages_theme` (default `classic`)
  and with `cloudpanel_error_pages_env` (languages and the rest, as on the Traefik hosts); no
  container keeps running, and a new image, theme or environment exports them again. nginx starts
  each page in the first language of the browser that the pages offer. The default codes
  (`cloudpanel_error_pages_default_codes`, default `502, 504, 413, 414`) are `error_page` lines at
  http level (`sites-enabled/noix-error-pages-http.conf`), which a vhost's own `error_page`
  replaces; `include /etc/nginx/noix-error-pages.conf;` in each server block serves the files.
  The role adds that line to CloudPanel's system vhost templates (new sites; CloudPanel imports
  them again every day and on updates, so every run checks them) and once to each existing
  site's vhost, in CloudPanel's database (what the vhost editor shows and saves) and in the vhost
  file (LF or CRLF, as the vhost editor stored it). A site whose include was removed in the
  vhost editor is reported, never changed again (fact `cloudpanel_error_pages_without`; the
  record keeps the site's id and creation time, so a site recreated under the same domain counts
  as new, and a lost record, or an include added by hand before the first run, reports instead
  of patching, fact `cloudpanel_error_pages_record_lost`). Nothing nginx rejects is left in place: an nginx
  configuration that fails `nginx -t` before the run is reported as such and nothing is changed;
  the vhosts are written, `nginx -t` runs before CloudPanel's database is committed, and when it
  or the commit fails, each file is restored on its own (a file that cannot be restored is
  named), the transaction is rolled back and the run fails; the three nginx files are kept with
  a backup until `nginx -t` passed. System templates with an `error_page` of their
  own are reported (fact `cloudpanel_error_pages_template_overrides`). A new export goes live
  with one rename and checks that every page has the theme.
  `include /etc/nginx/noix-error-pages-all.conf;` opts a site in to a page for every 4xx and 5xx.
- `cloudpanel`: maintenance switch. `/usr/local/sbin/noix-maintenance on|off|status` shows the
  maintenance page instead of the 5xx pages nginx generates, on every site of the server, and
  reloads nginx; sites that answer are not affected. It runs `nginx -t` first and switches
  nothing when it fails, and switches back when the reload fails. Every run sets it to
  `cloudpanel_maintenance` (default `false`).
- `noixdev.infra.warn`: action that shows a message as an Ansible warning without failing the
  run (used by `cloudpanel`).
- Tests: the Docker test suites run locally only, with `tests/all.sh` (all suites or the named
  ones, a summary with each suite's result and runtime). CI runs `ansible-lint` and `shellcheck`.
- Tests: a release needs a signed attestation of the local run: `tests/attest.sh` runs the suites
  that need it and publishes the SSH-signed result as a git note (`refs/notes/tests`) and the commit
  status `tests/local`; the tag workflow `release-gate.yml` verifies it
  (`.github/scripts/verify-tests-attestation.sh`) and flags a tag without a green one.
  `tests/attest.sh` refuses to start while a variable that narrows the suites is set (such as
  `HOST_UBUNTU` or `STUB_ONLY`), or when Docker cannot run `linux/amd64` images (the harbor
  suite needs them; on Apple silicon Docker Desktop needs Rosetta 2). `tests/all.sh --summary
  FILE` writes a machine-readable summary.
- Tests: the signed run is incremental. `tests/attest.sh` runs an entry (a suite, `host` and
  `services` once per Ubuntu release) only when its files changed, its last run was red or is
  older than 28 days, or a shared or unmapped file changed, and carries it from the newest valid
  signed run otherwise; `--plan` shows the decision and runs and signs nothing (it still
  replaces the local notes with origin's, dropping notes that exist only locally), `--all`
  runs everything, and a commit that changes only ignored files (such as `CHANGELOG.md`) needs no Docker. The map
  is `tests/suites.conf` (`[ignore]`, `[shared]`, `[suite <name>]`), checked by
  `attest_carry.py check-map` in the selftest. The release check accepts schema 1 and 2 notes,
  proves every carried entry against its source note, and refuses an entry older than 30 days at
  check time. `services` is part of the signed run as `services-24.04` and `services-26.04`
  (on Apple silicon with the note "mysql via systemctl shim"), and `tests/all.sh` accepts entry
  labels. New knobs that `tests/attest.sh` refuses: `SERVICES_UBUNTU`, `NOIXDEV_INFRA_SERVICES`
  and the n8n, paperless, tandoor and mailcow volume ones. Suites source `tests/lib/suite.sh`
  (`noix_exit_guard`, `noix_done`) so that macOS bash 3.2 cannot report a `set -u` error as green.

## 0.4.0 — 2026-11-11

- `dns`: new role that runs CoreDNS on the host network. It answers `dns_records` (names with
  IPv4 and IPv6 addresses, `dns_ttl`) for the clients in `dns_allow` (all others are REFUSED) and
  forwards everything else to `dns_upstreams`, cached for `dns_cache` seconds. Records are served
  from a managed hosts file (not the host's `/etc/hosts`), and changes to them apply without a
  restart. It binds only `dns_bind` (wildcard addresses are refused), plus the node's Tailscale
  addresses with `dns_bind_tailscale`. Further variables: `dns_image`, `dns_dir`, `dns_project`,
  `dns_log_queries`, `dns_cpus`, `dns_memory`. The container is read-only without capabilities
  except `NET_BIND_SERVICE` and cannot gain privileges, and is recreated when the Corefile or
  the compose file changes.
  `dns_allow` must not contain `0.0.0.0/0` or `::/0`.
- `base`: `base_nonlocal_bind` (and `base_sshd_listen_addresses`) now also sets
  `net.ipv6.ip_nonlocal_bind`, so services can bind IPv6 addresses that are not up yet. It is
  skipped on a kernel without IPv6 (`ipv6.disable=1`).
- `traefik`: `traefik_acme_challenge: http` issues certificates with HTTP-01 on
  `traefik_acme_http_entrypoint` (an entrypoint on host port 80), one per router host, without a
  DNS API. The cert resolver is named after the challenge (`dns` or `http`); `dns` stays the
  default.
- `base`: the static route unit is started by the role itself, not only by a handler, so a run
  that failed after writing the script no longer leaves the routes unapplied.

## 0.3.0 — 2026-11-10

- `traefik`: entrypoints take `host_port`, the port published on the host (default: `port`), so
  two entrypoints can share a host port on different bind addresses. A redirect to such an
  entrypoint goes to its `host_port`.
- `traefik`: entrypoints take `middlewares`, which every router on the entrypoint gets; not
  allowed together with `redirect_to`.
- `traefik`: `traefik_docker_allow_empty_services` sets the Docker provider's
  `allowEmptyServices`, so containers without a healthy server keep their router (Traefik v3 answers them with 500, not 503).
- `traefik`: optional error pages (`traefik_error_pages_*`, off by default). The role writes
  `dynamic/error-pages.yml` with the middlewares `error-pages-errors` and
  `error-pages-compress`, which it attaches to the listed entrypoints, routers that answer with
  a fixed page (catch-all for unknown hosts, guards for names that must not be served on an
  entrypoint) and the service `error-pages`. Turning the feature off removes the file after
  Traefik has restarted without the middlewares.
- `traefik`: the error pages container (`traefik_error_pages_image`, default
  `noixdev/error-pages:1`) runs in the Traefik compose project as service `error-pages`:
  read-only, as 65532, without capabilities, with the image's healthcheck, CPU and memory limits
  and a volume on `/data` for maintenance mode. `traefik_error_pages_env` sets its environment
  (default theme `glass`, languages `en,de`). With `traefik_error_pages_container: false` it is
  not run and `traefik_error_pages_url` points at a service elsewhere.

## 0.2.0 — 2026-11-10

- Role `fail2ban`: journal backend, nftables bans, `sshd` and `recidive` jails, extra jails.
- Role `crowdsec`: CrowdSec and the iptables firewall bouncer from the official repository
  (key fingerprint checked), collections, acquisitions, allowlist parser, `INPUT` and
  `DOCKER-USER` chains, optional console enrollment.
- Shared `security_allowlist`, read by `fail2ban` and `crowdsec`, so management networks are
  never banned; entries are checked to be IP addresses or CIDRs.
- `base`: the sshd hardening drop-in now also enforces public-key-only authentication, connection
  and session limits, client keepalives, no agent forwarding, tunnels or gateway ports,
  `LogLevel VERBOSE` and modern key exchange, cipher and MAC lists. New variables
  `base_sshd_permit_root_login`, `base_sshd_allow_users`, `base_sshd_allow_tcp_forwarding` and
  others; see the role's argument specs.
- Roles `base`, `docker`, `tailscale`, `traefik`, `portainer`, `pulsix_manager`, `pulsix_worker`.
- Supported on Ubuntu 24.04 and 26.04; host roles are tested on both (`tests/host/run.sh`).
