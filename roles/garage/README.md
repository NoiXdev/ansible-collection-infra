# garage

Runs Garage, an S3-compatible object store, as a single node in Docker Compose
behind the `traefik` role: buckets with quotas and access keys with exact
permissions from variables, Garage's web interface on entrypoints of its own,
and a backup of the metadata before every update with a rollback when an
update fails.

Docker comes from the playbook (the `docker` role); the role checks for it.
`garage_rpc_secret`, `garage_admin_token` and `garage_hostname` are required
(keep the secrets in a vault). The full reference is in
`meta/argument_specs.yml`, the defaults in `defaults/main.yml`.

## Variables

| Variable | Default | Purpose |
|---|---|---|
| `garage_version` | `v2.6.0` | Garage release, `vX.Y.Z`, v2.5.0 or newer within v2; no `latest` |
| `garage_image` | `dxflrs/garage` | Image repository |
| `garage_dir` | `/opt/garage` | The compose project: compose file, `garage.toml` (root, 0600), markers, backups of updates |
| `garage_data_dir` | `/srv/garage/data` | The objects' data blocks (a large disk) |
| `garage_meta_dir` | `/srv/garage/meta` | The metadata database and its snapshots (fast storage) |
| `garage_db_engine` | `lmdb` | Metadata engine, `lmdb` or `sqlite`; fixed once installed |
| `garage_rpc_secret` | required | 32 bytes as 64 hex characters (`openssl rand -hex 32`) |
| `garage_admin_token` | required | Token of the admin API and the web interface, 32 or more characters of `A-Za-z0-9+/=._~-` (`openssl rand -base64 32`) |
| `garage_region` | `garage` | The S3 region clients name |
| `garage_zone` | `dc1` | The node's zone in the layout |
| `garage_capacity` | the data partition | The node's capacity in the layout, bytes or a size (`500G`, `2TiB`); a weight, not a quota. Without it the size of the data partition is taken once, when the node gets its role |
| `garage_hostname` | required | The host name Traefik routes to the S3 API |
| `garage_traefik_network` | `proxy` | Traefik's network |
| `garage_traefik_entrypoints` | required | Entrypoints of the S3 router |
| `garage_traefik_middlewares` | `[]` | Middlewares of the S3 router |
| `garage_traefik_priority` | `100` | Priority of the routers |
| `garage_ui_hostname` | `""` | The host name of the web interface; empty: no router for it |
| `garage_traefik_ui_entrypoints` | required with a UI hostname | Entrypoints of the web interface's router; there is no fallback to the S3 ones |
| `garage_traefik_ui_middlewares` | `[]` | Middlewares of the web interface's router (an IP allowlist, for example) |
| `garage_admin_local_port` | `3903` | The admin port on the host's `127.0.0.1`, for the role's own calls |
| `garage_metadata_snapshot_interval` | `6h` | Garage's own snapshots of the metadata into `<meta>/snapshots`; empty: off |
| `garage_buckets` | `[]` | Buckets, see below |
| `garage_keys` | `[]` | Access keys, see below |
| `garage_backups_keep` | `3` | Backups of updates that are kept |
| `garage_health_timeout` | `120` | Seconds to wait for the admin API and for `/health` |

## Buckets and keys

```yaml
garage_buckets:
  - name: photos
    quota_size: 50G        # omitted: no size quota
    quota_objects: 100000  # omitted: no object quota
  - name: old-logs
    state: absent          # deleted when it is empty

garage_keys:
  - name: photo-app
    id: GK0123456789abcdef01234567                 # GK + 24 lowercase hex
    secret: "{{ vault_garage_photo_app_secret }}"  # 64 lowercase hex
    buckets:
      - bucket: photos
        read: true
        write: true        # owner: false by default
    create_bucket: false
  - name: retired
    id: GKfedcba9876543210fedcba98
    state: absent
```

Make an ID with `echo GK$(openssl rand -hex 12)` and a secret with
`openssl rand -hex 32`.

- A bucket in `garage_buckets` is **managed**: it is created when missing and
  its quotas are set exactly (an omitted quota is removed). `absent` deletes
  it; a bucket that still holds objects stops the run before any change, with
  its name.
- A key in `garage_keys` is imported with its ID and secret when missing,
  renamed back when its name was changed (in the web interface, say), and gets
  exactly the listed permissions on the managed buckets: a managed bucket it
  does not list gets no permission for it. `create_bucket` lets it create
  buckets through S3.
- **Unmanaged** buckets and keys (made in the web interface, or a bucket a key
  with `create_bucket` made through S3, which that key owns) are left alone. A
  key may list an unmanaged bucket that exists; the role then sets what is
  listed there but takes nothing away.
- A key's secret cannot change: a key whose stored secret differs from the
  variable stops the run (without showing either). To rotate, add a key with a
  new ID and set the old one `absent`. A deleted ID can never be imported again.
- Bucket names are S3 bucket names (lowercase); requests are path-style
  (`https://<garage_hostname>/<bucket>/<key>`).

## Network and web interface

Garage joins Traefik's network; no port is published to the outside. The S3
API (port 3900) and the admin port (3903) are reachable by every container on
that network too: the keys and the admin token protect them, not the network.
Apps on the same host may use `http://garage:3900` there. The admin port is
also published on the host's `127.0.0.1` (`garage_admin_local_port`) for the
role's own calls.

With `garage_ui_hostname` set, a second router serves the web interface and
the admin API it calls on `garage_traefik_ui_entrypoints`. The admin token logs
in. Put it only on an internal entrypoint or behind HTTPS and an allowlist,
never on a public one over plain HTTP. `/metrics` asks for a token too (the
SHA-256 of the admin token).

## Updates, backups and rollbacks

A newer `garage_version` pulls the image first, then stops Garage and copies
its metadata, compose file and `garage.toml` into
`<garage_dir>/backups/<UTC time>-<from>-to-<to>` (root, 0700), and starts the
new version. A version that does not become healthy is rolled back: Garage
stops, the metadata of the backup is put back (the failed one is kept as
`meta-failed` in the backup), the old version starts, and `update-failed`
refuses that version until `garage_version` changes. A downgrade and a major
version (v3) are refused before any change; Garage's upgrade guide covers
majors. The data directory is not copied: updates within v2 keep its format.

The role does not back up the objects. Back up `garage_data_dir` and
`<garage_meta_dir>/snapshots` (Garage's snapshots of the metadata, every
`garage_metadata_snapshot_interval`) with the `backrest` role, or copy the
buckets to a second instance.

## Limits

- One node, one copy of every object (`replication_factor = 1`).
- A change of `garage_db_engine` on an installed node is refused (convert with
  `garage convert-db` by hand), and so is a change of `garage_data_dir` or
  `garage_meta_dir` (move the directory by hand with Garage stopped). The
  three directories must not lie inside each other.
- A run without changes starts nothing: a stopped Garage fails the run with
  its service named.
