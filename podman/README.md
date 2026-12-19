# Shared Podman infrastructure

Reusable local services for any application. Each service folder is an independent
Compose project. PostgreSQL is a shared database server, Redis provides two
independent runtime and session instances, Caddy provides configurable HTTPS,
and the observability services collect general application logs.

## Service overview

| Project | Compose file (relative to this folder) | Default host endpoints |
| --- | --- | --- |
| postgres | postgres-dockerCompose/compose.yml | PostgreSQL: 127.0.0.1:5432 |
| redis | redis-dockerCompose/compose.yml | Runtime: 127.0.0.1:6379; Session: 127.0.0.1:6380 |
| caddy | caddy-dockerCompose/compose.yml | HTTPS: 127.0.0.1:8010 |
| observability | observability-dockerCompose/compose.yml | ClickHouse: 8123/9000; Grafana: 3001; Vector: internal |
| signoz | observability-dockerCompose/signoz/pours/deployment/compose.local.yaml (generated) | UI: 8080; OTLP: 4317/4318 |
| signoz-logs | observability-dockerCompose/signoz/compose.vector.yml | Vector: internal |

Default published ports are loopback-only. Services are independent of any
application repository. Applications running natively can use localhost; those
running in containers can join the external `shared_services` network.

## 1. One-time machine setup

Install Podman Desktop for your platform with its Compose provider. On a 32 GB
Apple Silicon Mac, a reasonable starting allocation for this full stack is
6 CPUs, 16 GB memory and 100 GB VM disk. Monitor resource usage; the optional
SigNoz deployment has its own storage and collector. Kubernetes and kubectl
are not required.

```sh
podman machine list
# Only if no machine exists:
podman machine init --cpus 6 --memory 16384 --disk-size 100
# Start an existing stopped machine:
podman machine start
podman info
podman compose version
```

Podman Desktop may show Docker Desktop containers too. They use separate
engines. Avoid starting both engines' services on the same host ports;
use `podman compose` explicitly.

## 2. Configuration and storage

From the repository root:

```sh
git pull
cd podman
test -f .env || cp .env.example .env
chmod 600 .env
```

Fill in the settings in `.env` using [the template](.env.example).
If you already have a local `.env`, merge the new variables and defaults
manually, removing obsolete settings. Do not overwrite existing secrets
unless deliberately resetting them. All Compose commands use the one shared
`.env` explicitly, independent of project folders.

| Setting | Purpose/default |
| --- | --- |
| DOCKER_DATA_ROOT | /Users/gauravagrwl/Documents/lab/docker_data |
| SERVICES_NETWORK_NAME | shared_services |
| POSTGRES_USER | admin (initial administrator; configurable) |
| POSTGRES_PASSWORD | Your initial database administrator password |
| POSTGRES_DB | postgres; additional databases are created independently |
| CLICKHOUSE_ADMIN_PASSWORD | SQL administrator password |
| CLICKHOUSE_VECTOR_PASSWORD | At least 32 hexadecimal characters |
| CLICKHOUSE_GRAFANA_PASSWORD | At least 32 hexadecimal characters |
| GRAFANA_ADMIN_PASSWORD | Grafana UI administrator password |
| CONTAINER_LOGS_ROOT | /Users/gauravagrwl/Documents/lab/docker_data/container_logs |
| CADDY_BIND_ADDRESS, CADDY_TLS_HOST, CADDY_HOST_PORT | HTTPS listener, host/IP and port |
| CADDY_ROUTE_PATH | /* by default; use a narrower path when desired |
| CADDY_UPSTREAM | host.containers.internal:8002 by default; set your application's upstream |
| CONTAINER_LOG_INCLUDE_PREFIX | Optional application container name prefix for stdout collection; never include infrastructure |

### Generate service passwords

Generate a single password locally:

```sh
openssl rand -hex 24
```

Generate separate, labeled passwords for all services in one command:

```sh
for key in POSTGRES_PASSWORD CLICKHOUSE_ADMIN_PASSWORD CLICKHOUSE_VECTOR_PASSWORD CLICKHOUSE_GRAFANA_PASSWORD GRAFANA_ADMIN_PASSWORD; do
  printf '%s=%s\n' "$key" "$(openssl rand -hex 24)"
done
```

Each command generates 24 random bytes represented by 48 hexadecimal
characters. Copy the values into their corresponding existing entries in
`.env`; do not append duplicate keys. Fill empty values on fresh installations.
For existing deployments, preserve passwords and follow the password rotation
section below if a change is required.

| Password | Used by |
| --- | --- |
| POSTGRES_PASSWORD | PostgreSQL administrator and configured database clients |
| CLICKHOUSE_ADMIN_PASSWORD | ClickHouse administrator |
| CLICKHOUSE_VECTOR_PASSWORD | Vector log ingestion account (used automatically) |
| CLICKHOUSE_GRAFANA_PASSWORD | Grafana read-only ClickHouse account (used automatically) |
| GRAFANA_ADMIN_PASSWORD | Grafana UI login, username admin |

Keep passwords in your untracked local `.env` or a password manager; you do
not need to memorize them. Do not commit or share generated passwords.

```sh
chmod 600 .env
```

SigNoz has its own initial account setup. Redis currently has no
application-level password. Do not expose databases, unauthenticated Redis,
or the engine API to untrusted networks.

### Data root

```text
docker_data/
├── podman_postgres_data/
├── podman_redis_runtime_data/
├── podman_caddy_data/
├── podman_caddy_config/
├── podman_clickhouse_data/
├── podman_clickhouse_server_logs/
├── podman_grafana_data/
├── podman_vector_data/
├── podman_vector_signoz_data/
├── podman_signoz_data/
└── container_logs/
    ├── demo_logs/
    └── another_app_logs/
```

Prepare default directories once before starting:

```sh
sh prepare-data-dirs.sh
podman network exists shared_services || podman network create shared_services
podman network ls
```

For a custom root, pass the absolute path explicitly to the script
(`sh prepare-data-dirs.sh /your/data/root`), set it in `.env`, set CONTAINER_LOGS_ROOT to the corresponding container_logs directory, and use the custom root for the SigNoz generator. The helper
does not source `.env`. The network command must use the configured network name.

### Standard application log directory

Applications that write log files use the following shared directory:

```text
/Users/gauravagrwl/Documents/lab/docker_data/container_logs/<app_name>_logs/
```

Both observers bind the shared root read-only at `/var/log/applications`.
Vector recursively discovers new `*.log` and rotated `*.log.*` files
beneath any immediate `*_logs` application directory. The folder name
without the `_logs` suffix becomes the `application` field. There is no
list of application names in Vector and no Vector configuration change,
recreation or restart is required when a new app is deployed.

Example new application's Compose configuration (inside that application's
own Compose file):

```yaml
services:
  app:
    environment:
      LOG_DIR: /app/logs
    volumes:
      - "${CONTAINER_LOGS_ROOT}/demo_logs:/app/logs"
```

Create the application's host folder before deployment:

```sh
mkdir -p /Users/gauravagrwl/Documents/lab/docker_data/container_logs/demo_logs
```

For a native application, configure its file logger directly with the same
host directory. Browser-only applications cannot write host files directly:
forward their logs to a backend collector that writes into the appropriate
application folder. Container stdout alone is not an application file log;
configure the application to write files, or use the optional stdout
collection below. Use distinct folder names, suitable write permissions and
log rotation. Observers never need write access to the shared root.

### Infrastructure logging policy

The shared `container_logs/` directory is for application logs only. Do not
create log folders or configure automatic ingestion for PostgreSQL, Redis Runtime,
Redis Session, Caddy, ClickHouse, Grafana, Vector, SigNoz or other supporting
infrastructure services. Those services retain their existing logging behavior
and storage locations. Inspect their console logs on demand with Podman:

```sh
podman logs --tail=100 postgres
podman logs --tail=100 redis_runtime
podman logs --tail=100 redis_session
podman logs --tail=100 caddy
podman compose --env-file .env -p observability -f observability-dockerCompose/compose.yml logs --tail=100 clickhouse grafana vector
```

ClickHouse's own server logs remain in `podman_clickhouse_server_logs/`. The
application observability database is not used to ingest infrastructure logs.
This also avoids collecting Vector's own output or creating feedback loops.

Check host mount visibility if using the default machine:

```sh
podman machine ssh podman-machine-default ls -ld /Users/gauravagrwl/Documents/lab/docker_data
```

### Upgrading an existing deployment

Compose project names and the shared network are now generic. Before switching
to the new configuration, stop the applications and old Compose projects using
their original Compose files/project names (while those files are still
available). Alternatively inspect `podman ps -a` and stop/remove only the
identified old containers. Do not remove unrelated containers or directories.
If you already removed old containers and their data, follow the clean setup
above. Old passwords, bind mounts and database files are not automatically
moved. New project names must not run alongside old containers bound to the
same ports or writing to the same data directories. Set the updated variables
in your local `.env` before starting the new projects.

## 3. PostgreSQL / TimescaleDB

```sh
podman compose --env-file .env -p postgres -f postgres-dockerCompose/compose.yml up -d
podman compose --env-file .env -p postgres -f postgres-dockerCompose/compose.yml ps
podman logs --tail=50 postgres
podman exec postgres sh -c 'pg_isready -U "$POSTGRES_USER" -d "$POSTGRES_DB"'
podman exec postgres sh -c 'PGPASSWORD="$POSTGRES_PASSWORD" psql -h 127.0.0.1 -U "$POSTGRES_USER" -d "$POSTGRES_DB" -c "SELECT current_database(), current_user, version();"'
```

DBeaver connection:

| Field | Value |
| --- | --- |
| Driver | PostgreSQL |
| Host | 127.0.0.1 (or postgres on shared container network) |
| Port | 5432 |
| Database | postgres or your chosen database |
| Username | POSTGRES_USER from .env |
| Password | POSTGRES_PASSWORD from .env |

Run these queries to verify the connection and database catalog:

```sql
SELECT current_database(), current_user, version();
SELECT datname FROM pg_database WHERE NOT datistemplate ORDER BY datname;
SELECT extname, extversion FROM pg_extension WHERE extname = 'timescaledb';
```

The configured image is PostgreSQL 16 with TimescaleDB 2.15.0. The extension is
installed per database; enable it in any application database that needs it.

### Create independent databases

Run once as an administrator, with application-specific names:

```sql
CREATE ROLE app_user LOGIN;
-- Set the user's password securely through your database client.
CREATE DATABASE app_db OWNER app_user;
```

Run CREATE DATABASE outside a transaction. Connect to the new database with an
authorized administrator if the extension is needed:

```sql
CREATE EXTENSION IF NOT EXISTS timescaledb;
```

Each client can use its own database and least-privilege account. The
`POSTGRES_DB` and `POSTGRES_USER` variables only initialize a new database
directory. Changing them after creation does not rename or recreate databases
or roles. Rotate existing role passwords through PostgreSQL, then update
client settings.

## 4. Redis Runtime and Session

| Instance | Host port | Purpose | Persistence |
| --- | --- | --- | --- |
| redis_runtime | 6379 | Shared runtime state, hot data, streams, caching | AOF, fsync every second; noeviction |
| redis_session | 6380 | Sessions and short-lived application state | No RDB or AOF; tmpfs; volatile-ttl |

```sh
podman compose --env-file .env -p redis -f redis-dockerCompose/compose.yml up -d
podman compose --env-file .env -p redis -f redis-dockerCompose/compose.yml ps
podman exec redis_runtime redis-cli ping
podman exec redis_session redis-cli ping
podman exec redis_runtime redis-cli CONFIG GET appendonly appendfsync maxmemory-policy
podman exec redis_session redis-cli CONFIG GET appendonly save maxmemory-policy
podman exec redis_runtime redis-cli INFO persistence
nc -vz 127.0.0.1 6379
nc -vz 127.0.0.1 6380
```

Both PINGs should return PONG. Use `redis://127.0.0.1:6379/0` for runtime and
`redis://127.0.0.1:6380/0` for session. Containerized clients on the shared
network use `redis_runtime:6379` and `redis_session:6379`. Use application-specific
key prefixes to avoid collisions. These are two shared servers, not security
boundaries between applications. Configure ACLs, memory limits and stream
retention according to workload; no maxmemory cap is currently set. AOF
does not guarantee zero data loss on a sudden crash.

## 5. Caddy HTTPS reverse proxy

Set Caddy variables in `.env` for the desired upstream. For a native
application, use `host.containers.internal:8002` or the actual port. For a
containerized application, use its name and port on the shared network.
The default route is `/*`; set `CADDY_ROUTE_PATH=/callback` (or any
application-specific path) to proxy only that path. To serve several upstreams
simultaneously, define additional site/route blocks in Caddyfile.

```sh
podman compose --env-file .env -p caddy -f caddy-dockerCompose/compose.yml up -d
podman compose --env-file .env -p caddy -f caddy-dockerCompose/compose.yml ps
podman logs --tail=50 caddy
podman exec caddy caddy validate --config /etc/caddy/Caddyfile --adapter caddyfile
podman cp caddy:/data/caddy/pki/authorities/local/root.crt ./caddy-local-root.crt
curl --cacert ./caddy-local-root.crt -sS -o /dev/null -w 'TLS/HTTP status: %{http_code}\n' https://127.0.0.1:8010/
```

A fresh Caddy data directory creates a new local CA. Export only its public
root certificate, verify it, and trust it in the local client/Keychain if
needed. Never export the private CA key or disable TLS verification. Adjust
the curl URL for your chosen host and port. A 502 means the proxy listener is
running but the configured backend is not reachable.

## 6. ClickHouse, Grafana and Vector

One Compose project: application's log files → Vector → ClickHouse → Grafana.

```sh
podman compose --env-file .env -p observability -f observability-dockerCompose/compose.yml config --services
podman compose --env-file .env -p observability -f observability-dockerCompose/compose.yml up -d
podman compose --env-file .env -p observability -f observability-dockerCompose/compose.yml ps
podman compose --env-file .env -p observability -f observability-dockerCompose/compose.yml logs --tail=100 vector
```

Test ingestion by placing an original test line in one of the configured log
directories. Example using a new application directory:

```sh
mkdir -p /Users/gauravagrwl/Documents/lab/docker_data/container_logs/demo_logs
printf '%s\n' '{"level":"INFO","message":"Observability test","event_type":"healthcheck"}' >> /Users/gauravagrwl/Documents/lab/docker_data/container_logs/demo_logs/demo.log
podman compose --env-file .env -p observability -f observability-dockerCompose/compose.yml exec clickhouse \
  sh -c 'clickhouse-client --user "$CLICKHOUSE_USER" --password "$CLICKHOUSE_PASSWORD" --query "SELECT application, count() FROM observability.application_logs GROUP BY application"'
```

| Service | Connection |
| --- | --- |
| Grafana | http://localhost:3001, user admin, GRAFANA_ADMIN_PASSWORD |
| ClickHouse HTTP | 127.0.0.1:8123 (DBeaver HTTP driver) |
| ClickHouse native | 127.0.0.1:9000 |
| ClickHouse database | observability |
| ClickHouse admin | observability_admin, CLICKHOUSE_ADMIN_PASSWORD |

In Grafana Explore select **Application Logs (ClickHouse)** and an appropriate
time range. The provisioned account is read-only; use the administrative
ClickHouse connection to create tables and views. Vector writes to
`observability.application_logs`. Generic projected columns support
application, stream, severity, request ID, trace ID, event type and user ID.
The original log line is saved in `raw_json`, so application-specific fields
remain queryable without changing the shared ingestion schema.

```sql
SELECT event_time, application, level, message, request_id, trace_id
FROM observability.application_logs
ORDER BY event_time DESC
LIMIT 100;

SELECT event_time, application, message, raw_json
FROM observability.application_logs
WHERE level IN ('ERROR', 'CRITICAL')
ORDER BY event_time DESC
LIMIT 100;

CREATE VIEW IF NOT EXISTS observability.application_errors AS
SELECT * FROM observability.application_logs
WHERE level IN ('ERROR', 'CRITICAL');
```

The application label is derived from the folder name (or container name for optional stdout collection). Any application field inside the JSON remains available in raw_json. Numeric `_timestamp` is interpreted as
epoch microseconds. Vector reads new file inputs from the beginning and keeps
checkpoints under its data directory. It does not rewrite or delete source logs.

### Retention

Fresh ClickHouse log tables expire rows **15 days after ingestion**. Cleanup is
asynchronous. To change an existing generic table's retention, use:

```sql
ALTER TABLE observability.application_logs
MODIFY TTL toDateTime(ingested_at) + INTERVAL 15 DAY DELETE;
```

This does not apply to PostgreSQL application data, the host log files or
SigNoz. Configure source log rotation and optional SigNoz retention separately.

For an existing ClickHouse data directory (not required for a fresh setup),
the bootstrap may not re-run on restart. Before switching Vector to the new
table, execute the idempotent init script with the current container credentials:

```sh
podman compose --env-file .env -p observability -f observability-dockerCompose/compose.yml exec clickhouse sh /docker-entrypoint-initdb.d/01-observability.sh
```

If an old persisted ClickHouse instance is being upgraded, use an administrative
client to initialize the new schema before recreating the observability
services; the new healthcheck expects the generic table. Earlier log tables
are not automatically copied or dropped. A new Grafana data source UID is used.

### Optional Grafana PostgreSQL data source

```sh
podman compose --env-file .env -p observability -f observability-dockerCompose/compose.yml -f observability-dockerCompose/compose.grafana-postgres.yml up -d
```

Add a PostgreSQL data source in Grafana using `postgres:5432` and the selected
database, preferably with a dedicated read-only role.

## 7. Optional SigNoz

SigNoz has separate storage; do not attach it to the standalone ClickHouse
data directory. Both log stacks can ingest the same files independently but
this duplicates storage and processing. Podman support is best-effort;
the generated deployment is not validated with a live Podman engine here.

Install Foundry's `foundryctl` following [SigNoz's Docker installation
documentation](https://signoz.io/docs/install/docker/), and Python 3.
From this folder:

```sh
podman network exists signoz_ingest || podman network create signoz_ingest
cd observability-dockerCompose/signoz
foundryctl forge -f casting.yaml
python3 -m venv .venv
.venv/bin/pip install PyYAML
.venv/bin/python prepare.py
cd pours/deployment
podman compose -p signoz -f compose.local.yaml config --services
podman compose -p signoz -f compose.local.yaml up -d
podman compose -p signoz -f compose.local.yaml ps
cd ../../../..
podman compose --env-file .env -p signoz-logs -f observability-dockerCompose/signoz/compose.vector.yml up -d
podman compose --env-file .env -p signoz-logs -f observability-dockerCompose/signoz/compose.vector.yml logs --tail=100 vector
```

If using a custom data root, pass `--data-root /your/data/root` to prepare.py.
The generated local Compose binds ports to loopback, attaches the ingester
to `signoz_ingest`, and places data under `podman_signoz_data/`.
Open http://localhost:8080, create the first account and inspect Logs. The
Vector sender uses OTLP/HTTP on the private ingestion network. Set the log
retention in the SigNoz deployment separately from ClickHouse.

### Optional application container stdout logs

Applications that log only to stdout/stderr can be monitored without writing
files. This override remains disabled by default and is for application
containers only. Do not enable it for infrastructure containers.

File inputs do not require access to the engine socket. Only enable the
override when needed for an application: even a read-only mount gives Vector
access to the Docker-compatible Podman API. Set `PODMAN_SOCKET` to the socket
path inside the Podman VM and `CONTAINER_LOG_INCLUDE_PREFIX` to a specific
application container-name prefix. Never use a wildcard or broad prefix that
includes infrastructure or the observers themselves. If an application writes
the same log messages to stdout and files, use one collection method to avoid
duplicates.

The following commands are optional, for application stdout collection only.
Do not run them as part of the default setup:

```sh
podman compose --env-file .env -p observability -f observability-dockerCompose/compose.yml -f observability-dockerCompose/compose.container-logs.yml up -d
podman compose --env-file .env -p signoz-logs -f observability-dockerCompose/signoz/compose.vector.yml -f observability-dockerCompose/signoz/compose.container-logs.yml up -d
```

Combine all enabled overrides into the same Compose invocation.

## 8. Daily operations

Run all commands from `podman/` unless explicitly changing directories.
Start only a stopped machine before starting services.

```sh
podman machine list
# If stopped: podman machine start
podman compose --env-file .env -p postgres -f postgres-dockerCompose/compose.yml up -d
podman compose --env-file .env -p redis -f redis-dockerCompose/compose.yml up -d
podman compose --env-file .env -p caddy -f caddy-dockerCompose/compose.yml up -d
podman compose --env-file .env -p observability -f observability-dockerCompose/compose.yml up -d
podman ps
```

Check PostgreSQL and Redis health before running dependent applications.
SigNoz starts separately, only if needed. Each application must configure
its own connection settings and perform any required schema initialization.

### Status and logs

```sh
podman ps -a
podman stats --no-stream
podman system df
podman network ls
podman logs --tail=100 postgres
podman logs --tail=100 redis_runtime
podman logs --tail=100 redis_session
podman logs --tail=100 caddy
podman compose --env-file .env -p observability -f observability-dockerCompose/compose.yml logs --tail=100 clickhouse grafana vector
du -sh /Users/gauravagrwl/Documents/lab/docker_data/podman_*
```

### Restart

```sh
podman compose --env-file .env -p postgres -f postgres-dockerCompose/compose.yml restart postgres
podman compose --env-file .env -p redis -f redis-dockerCompose/compose.yml restart redis_runtime
podman compose --env-file .env -p redis -f redis-dockerCompose/compose.yml restart redis_session
podman compose --env-file .env -p caddy -f caddy-dockerCompose/compose.yml restart caddy
podman compose --env-file .env -p observability -f observability-dockerCompose/compose.yml restart vector
podman compose --env-file .env -p signoz-logs -f observability-dockerCompose/signoz/compose.vector.yml restart vector
```

Redis Session restart discards its data. For updated environment or mounts,
use the matching `up -d --force-recreate` command instead of restart. Reuse
the project name and enabled overrides. Stop dependent clients first.

### Stop/remove containers (keep host data)

```sh
# Only if SigNoz was deployed:
podman compose --env-file .env -p signoz-logs -f observability-dockerCompose/signoz/compose.vector.yml down
(cd observability-dockerCompose/signoz/pours/deployment && podman compose -p signoz -f compose.local.yaml down)
# Core projects:
podman compose --env-file .env -p observability -f observability-dockerCompose/compose.yml down
podman compose --env-file .env -p caddy -f caddy-dockerCompose/compose.yml down
podman compose --env-file .env -p redis -f redis-dockerCompose/compose.yml down
podman compose --env-file .env -p postgres -f postgres-dockerCompose/compose.yml down
podman machine stop
```

Host bind-mounted data survives removing containers; the ephemeral session
instance does not. Never remove the entire shared host data root to reset one
service. To start a single service from scratch, stop its Compose project,
verify the specific directory and only remove that directory if its data is
no longer needed. Re-run the directory helper before recreation.

## 9. Troubleshooting

| Symptom | What to check |
| --- | --- |
| Podman offline | podman machine list; start the existing machine |
| Docker socket warning | Podman and Docker Desktop can coexist; use podman compose |
| Port conflicts | podman ps -a, other engine containers, lsof -nP -iTCP:5432 -sTCP:LISTEN (substitute port) |
| Missing mounts | Run the directory helper, verify configured log paths and VM visibility |
| Permissions | Check the exact mounted directory and container UID; do not recursively change the common data root |
| Database missing | Connect to postgres and create the client database if needed |
| Login failed | Match the client's settings and rotate existing account passwords securely |
| Redis unreachable | Run both PINGs and test ports 6379/6380 |
| Caddy TLS error | Verify/export the public root CA and trust it appropriately |
| Caddy 502 | Check chosen upstream host/port and application status |
| No logs | Verify the shared log root and app subdirectory, file globs, Vector logs, ClickHouse counts and UI time range |
| SigNoz failure | Check generated Compose, network, dependency health, resource usage and ports |

### Vector authentication (HTTP 403)

Vector 0.57 and later disable configuration environment-variable
interpolation by default. The observability Compose service explicitly enables
it for the local, controlled hex-only ClickHouse service password.
Keep the Compose configuration and local environment under your control.
The optional SigNoz application stdout override also enables interpolation
for its application-name filter; infrastructure stdout collection remains
disabled.

If Vector reports HTTP 403 while direct ClickHouse login works, pull the
latest configuration, recreate only Vector and check the new healthcheck:

```sh
podman compose --env-file .env -p observability -f observability-dockerCompose/compose.yml up -d --no-deps --force-recreate vector
podman compose --env-file .env -p observability -f observability-dockerCompose/compose.yml logs --tail=50 vector
```

Generate a new application test log after correcting authentication.
Previously rejected HTTP requests may have been dropped and will not be
automatically replayed.

### Configuration validation

```sh
podman compose --env-file .env -p observability -f observability-dockerCompose/compose.yml run --rm --no-deps vector validate --skip-healthchecks --config-dir /etc/vector/conf.d
podman compose --env-file .env -p signoz-logs -f observability-dockerCompose/signoz/compose.vector.yml run --rm vector validate --skip-healthchecks --config-dir /etc/vector/conf.d
```

### Password rotation

Changing `.env` updates the environment of recreated containers, but
persisted database roles and Grafana's administrator password may require
separate rotation.

For Grafana, change `GRAFANA_ADMIN_PASSWORD` in the local file, recreate Grafana
using the enabled Compose configuration, then:

```sh
podman compose --env-file .env -p observability -f observability-dockerCompose/compose.yml exec grafana \
  sh -c 'printf "%s\n" "$GF_SECURITY_ADMIN_PASSWORD" | grafana cli admin reset-admin-password --password-from-stdin'
```

For ClickHouse, rotate the SQL administrator and service credentials
(`vector_writer`, `grafana_reader`) as appropriate, update the local variables
and recreate consumers with matching passwords. For PostgreSQL, rotate the
role password in the database and update each client. Do not delete data
directories to rotate credentials.

## Validation

The shared configurations are checked statically. Live startup and integration
testing must be performed in the target Podman machine, particularly for
optional SigNoz and Vector ingestion.
