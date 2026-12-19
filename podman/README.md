# Podman services for Stock Trading

This directory is independent of `openobserve/` and `stock-trading/`. Existing Docker
Compose configurations and the native application remain unchanged.
The `postgres-dockerCompose/`, `caddy-dockerCompose/` and `redis-dockerCompose/`
subfolders provide independent fresh Podman projects. Redis Runtime and Redis Session
share one Compose project but are separate Redis instances. See sections 7 and 8.

All observability services are grouped under `observability-dockerCompose/`.
ClickHouse, Grafana and Vector use its main Compose file. SigNoz and its own Vector
collector are under `observability-dockerCompose/signoz/` with separate projects.
Both log collectors reuse the common source configuration in `observability-dockerCompose/vector/`.
No Compose files are kept in the root of `podman/`.

Choose either stack, or run both to compare results:

| Stack | UI | Storage | Log collector |
| --- | --- | --- | --- |
| ClickHouse + Grafana | http://localhost:3001 | ClickHouse (HTTP 8123, native 9000) | Vector |
| SigNoz | http://localhost:8080 | SigNoz-managed ClickHouse + Keeper + PostgreSQL metadata | Vector → OTLP collector |

Both collectors tail the same three log directories used by OpenObserve, read-only.
Each has its own host-backed disk buffer/checkpoints. Initial startup reads historical files from
the beginning; restarting a collector uses its persisted checkpoints. SigNoz applies
its own retention policy; the custom ClickHouse table has a 30-day retention from ingest.
Running both uses additional memory, disk and ingestion capacity.

## Storage layout on macOS

All explicit persistent Podman data is bind-mounted from the existing host root:

```text
/Users/gauravagrwl/Documents/lab/docker_data/
├── podman_postgres_data/
├── podman_redis_runtime_data/
├── podman_caddy_data/
├── podman_caddy_config/
├── podman_clickhouse_data/
├── podman_clickhouse_server_logs/
├── podman_grafana_data/
├── podman_vector_data/
├── podman_vector_signoz_data/
└── podman_signoz_data/      # one subdirectory per generated SigNoz volume
```

The `podman_` prefix intentionally keeps the previous Docker subdirectories
untouched. Existing application log mounts are unchanged and read-only; Redis
Session is intentionally ephemeral. Images and container engine metadata are
still managed by Podman in its VM.

From `podman/`, retain your current `.env` and add (or update) the root setting:

```dotenv
DOCKER_DATA_ROOT=/Users/gauravagrwl/Documents/lab/docker_data
```

Prepare the new directories before starting Compose:

```sh
sh prepare-data-dirs.sh
```

For a non-default root, pass the same absolute path in `.env` and to
`sh prepare-data-dirs.sh /your/data/root`. If using SigNoz, pass the same root
to `observability-dockerCompose/signoz/prepare.py --data-root /your/data/root` when rendering the deployment.

Verify the root is visible **inside** the Podman machine (the default home
directory mount normally makes it available). Database images can require
ownership and filesystem semantics for their data directories; if you see a
permission error on Apple Silicon, inspect only the specific Podman data
directory and its container UID/mount permissions. Do not recursively
change permissions on the shared `docker_data` root or old Docker files.

### Existing Podman deployments

A previously started stack used engine-managed named volumes. The new mounts
start with fresh host directories. Recreate each affected project with the
same project name and `up -d --force-recreate` after stopping its previous
containers, using the commands below. Existing engine volumes are not
automatically migrated or deleted; Grafana preferences, ClickHouse data and
Vector checkpoints in those volumes are not carried forward. Vector will
read log files from the start. Caddy generates a fresh CA.

Host-bound data survives `down` (including `down -v`). To reset a host database
intentionally, stop its project, verify the exact directory and explicitly
remove only that service's files. Do not remove the root directory.

## 1. Prepare macOS / Podman

Install Podman and a Compose provider if not already installed. Check `podman machine
list` and `podman compose version`. Start your existing machine if it is stopped.
If none exists, use `podman machine init --cpus 4 --memory 8192` followed by
`podman machine start`. For both stacks and the trading database together, provision
more memory/disk based on usage. On Apple Silicon use native ARM64 images where supported.

From the repository:

```sh
cd podman
cp .env.example .env
chmod 600 .env
openssl rand -hex 24
```

Generate four different hex passwords with the command above and set the corresponding
variables in `.env`. Do not commit the file. Confirm the three host directories exist
and are shared by the Podman machine. Change the paths in `.env` as needed.

| Environment variable | Existing log stream |
| --- | --- |
| STOCK_TRADING_LOGS | stock_trading |
| STOCK_TRADING_LOCAL_LOGS | stock_trading_local |
| PERCENT_APP_LOGS | percent_local |

Keep broker credentials, account details and tokens out of application logs; both
stacks ingest the original log messages. The host-facing interfaces are local-only,
but do not use this dev setup on a public server without additional hardening.

## 2. ClickHouse + Grafana + Vector

Use these commands from the `podman/` directory. If you previously deployed
using the Compose files directly in `podman/`, keep the same project name,
and recreate the containers with the new file paths to refresh config binds:

```sh
podman compose --env-file .env -p trading-observability -f observability-dockerCompose/compose.yml up -d --force-recreate
```

If you were using an optional override, pass its new file path too. This
folder reorganization does not change the host data paths or container ports.

```sh
podman compose --env-file .env -p trading-observability -f observability-dockerCompose/compose.yml config --services
podman compose --env-file .env -p trading-observability -f observability-dockerCompose/compose.yml up -d
podman compose --env-file .env -p trading-observability -f observability-dockerCompose/compose.yml ps
podman compose --env-file .env -p trading-observability -f observability-dockerCompose/compose.yml logs --tail=100 vector
```

Open Grafana on http://localhost:3001 (user `admin`, password from `.env`).
The ClickHouse data source is provisioned; Grafana installs the ClickHouse plugin
at startup. Open **Explore** and select **Trading Logs (ClickHouse)**. Set the UI time
range to match the timestamps of the captured logs.

Directly connect DBeaver or another ClickHouse SQL client as `observability_admin`
using host `127.0.0.1`, HTTP port `8123`, database `observability` and
`CLICKHOUSE_ADMIN_PASSWORD`. This admin can create new tables and views. Grafana's
user is read-only; Vector's user has INSERT permissions only.

Example query to follow a signal:

```sql
SELECT event_time, stream, level, strategy_name, symbol, event_type, message
FROM observability.trading_logs
WHERE trading_signal_id = 33
ORDER BY event_time;
```

Example query to search for errors:

```sql
SELECT event_time, application, symbol, message, raw_json
FROM observability.trading_logs
WHERE level IN ('ERROR', 'CRITICAL') OR positionCaseInsensitive(message, 'BUY_SIGNAL_FAILED') > 0
ORDER BY event_time DESC
LIMIT 100;
```

Example SQL view (run as admin):

```sql
CREATE VIEW IF NOT EXISTS observability.buy_signal_errors AS
SELECT *
FROM observability.trading_logs
WHERE positionCaseInsensitive(message, 'BUY_SIGNAL_FAILED') > 0;
```

All JSON fields remain available in `raw_json`, including custom timing fields.
Use ClickHouse JSON functions for fields that are not dedicated table columns.
The application timestamp is preferred where parseable; the source timestamp is
the fallback. Numeric `_timestamp` is interpreted as Unix microseconds.

Check log rows:

```sh
podman compose --env-file .env -p trading-observability -f observability-dockerCompose/compose.yml exec clickhouse \
  sh -c 'clickhouse-client --user "$CLICKHOUSE_USER" --password "$CLICKHOUSE_PASSWORD" --query "SELECT stream, count() FROM observability.trading_logs GROUP BY stream"'
```

The ClickHouse bootstrap runs only for a fresh data directory. Changing passwords or
schema after first startup requires an explicit SQL migration/rotation; do not delete
data directories to apply changes.

## 3. Optional: existing PostgreSQL / TimescaleDB in Grafana

If `postgres` is running on the same Podman machine, Grafana can directly query it
without copying any data. Confirm the existing network (default
`stock_trading_dbnetwork`) exists, then add the override:

```sh
podman compose --env-file .env -p trading-observability -f observability-dockerCompose/compose.yml -f observability-dockerCompose/compose.grafana-postgres.yml up -d
```

In Grafana add a PostgreSQL data source: host `postgres:5432`, database
`market_test` (or your configured database), using a separate read-only PostgreSQL user. If PostgreSQL runs under
Docker or natively instead, use a reachable host endpoint such as
`host.containers.internal:5432` if that engine/host exposes it to Podman; verify
connectivity first. No PostgreSQL credentials are stored in this repository.
SigNoz is for telemetry, not a replacement for Grafana's arbitrary SQL data sources.

## 4. SigNoz (independent alternative)

Current SigNoz uses [Foundry](https://signoz.io/docs/install/docker/) to generate
its Compose stack with its internal database, collector and configuration. We commit
the casting file instead of copying an outdated upstream Compose file; Foundry
renders the current version's actual Compose locally. Podman is a best-effort
Compose-compatible deployment, not an officially supported SigNoz installation path.

Install `foundryctl` following the official link above. From the new
`observability-dockerCompose/signoz/` folder, generate the deployment; if you previously ran
Foundry in an old `signoz/` or `signoz-dockerCompose/` directory, stop that deployment before starting
this one and retain its generated files and lock until the new layout is verified. Install Python 3 and PyYAML
in a virtual environment, then render the deployment. The helper binds every
published port to localhost, joins the ingester to a dedicated Vector network and maps generated named data volumes into the host SigNoz directory.

From `podman/`:

```sh
podman network exists trading_signoz_ingest || podman network create trading_signoz_ingest
cd observability-dockerCompose/signoz
foundryctl forge -f casting.yaml
python3 -m venv .venv
.venv/bin/pip install PyYAML
.venv/bin/python prepare.py
cd pours/deployment
podman compose -p trading-signoz -f compose.local.yaml config --services
podman compose -p trading-signoz -f compose.local.yaml up -d
podman compose -p trading-signoz -f compose.local.yaml ps
cd ../../../..
podman compose --env-file .env -p trading-signoz-logs -f observability-dockerCompose/signoz/compose.vector.yml up -d
podman compose --env-file .env -p trading-signoz-logs -f observability-dockerCompose/signoz/compose.vector.yml logs --tail=100 vector
```

Visit http://localhost:8080, create your initial SigNoz account, then open Logs.
Filter by the `stream`, `application`, `symbol` or `trading_signal_id` attributes.
The default local OTLP ports are 4317 and 4318. Vector sends logs to the collector
over the private `trading_signoz_ingest` Podman network using OTLP/HTTP.
The SigNoz storage is not shared with the analytics ClickHouse container. Its generated persistent volumes are mapped into the host `podman_signoz_data/` subdirectories.
If Foundry changes the generated service layout or a Compose provider cannot honor
its health checks or dependency conditions, inspect the generated config before
starting again. Retain the generated lock/config locally for repeat deployments.

## 5. Optional Podman container stdout

The original OpenObserve Vector also collected Docker stdout. The optional Podman
override enables the equivalent with its Docker-compatible socket. This is disabled
by default because access to an engine socket grants significant control over the
engine, even on a read-only bind mount. It is not needed for the three file sources.

Find the socket **inside the machine** with `podman machine ssh` (rootless usually
`/run/user/<uid>/podman/podman.sock`; rootful usually `/run/podman/podman.sock`).
Confirm the engine socket is enabled and matches the active Podman connection.
Set `PODMAN_SOCKET` in `.env`. Update the include prefixes in
`observability-dockerCompose/vector/container-logs.yml` to match your actual app container names; monitoring
containers are intentionally excluded to avoid ingesting their own logs.

```sh
podman compose --env-file .env -p trading-observability -f observability-dockerCompose/compose.yml -f observability-dockerCompose/compose.container-logs.yml up -d
# Alternatively, for the separate SigNoz log collector:
podman compose --env-file .env -p trading-signoz-logs -f observability-dockerCompose/signoz/compose.vector.yml -f observability-dockerCompose/signoz/compose.container-logs.yml up -d
```

Avoid collecting the same events from stdout and files if the application writes both.

## 6. Stop/restart independently

```sh
podman compose --env-file .env -p trading-observability -f observability-dockerCompose/compose.yml down
podman compose --env-file .env -p trading-signoz-logs -f observability-dockerCompose/signoz/compose.vector.yml down
(cd observability-dockerCompose/signoz/pours/deployment && podman compose -p trading-signoz -f compose.local.yaml down)
```

These commands keep the host data directories. `down -v` does not delete bind-mounted host data; avoid volume-deletion flags unless you explicitly intend to remove engine volumes. For stacks started with overrides, use the same file list.

## Validation and troubleshooting

```sh
podman compose --env-file .env -p trading-observability -f observability-dockerCompose/compose.yml run --rm --no-deps vector validate --skip-healthchecks --config-dir /etc/vector/conf.d
podman compose --env-file .env -p trading-signoz-logs -f observability-dockerCompose/signoz/compose.vector.yml run --rm vector validate --skip-healthchecks --config-dir /etc/vector/conf.d
```

These commands validate the exact Vector version and config on your machine.
The committed YAML and bootstrap/helper scripts were statically checked; live
startup and log ingestion have not been tested on your Podman machine.

## 7. Independent PostgreSQL and Caddy projects

These use fresh host-backed Podman directories, not the original Docker database or Caddy
storage. No migration or restore is performed. Stop the old Docker PostgreSQL
and Caddy (or adjust host ports) before starting either replacement. Stop the
trading app before switching databases; the fresh database has no previous
trading records or app schema.

| Folder | Compose project | Container | Default host port |
| --- | --- | --- | --- |
| postgres-dockerCompose/ | postgres | postgres | 5432 |
| caddy-dockerCompose/ | stock_trading_caddy | schwab_oauth_tls | 8010 |

From `podman/`, keep your existing `.env` and add the new PostgreSQL/Caddy
settings from `.env.example`. Set `POSTGRES_PASSWORD` locally to match the native application's credentials,
and set `POSTGRES_DB` to its configured `DB_NAME` (currently `market_test` in the
mac-local profile). The other new settings have defaults in the Compose files. Never commit credentials.

Create the shared network once (use your configured network name if different):

```sh
podman network exists stock_trading_dbnetwork || podman network create stock_trading_dbnetwork
```

### PostgreSQL / TimescaleDB

The project, service and container are named `postgres`, independently of the
application's database name. One instance can host multiple application databases.
The `market_db` network alias remains temporarily for old containerized clients;
new containerized clients should use `postgres:5432`. Native app connections still
use `127.0.0.1:5432`.

If the earlier Podman `market_db` container is still running, stop it first
(`podman stop market_db`) to release port 5432. The earlier
`podman_market_db_data/` directory is not renamed or deleted automatically.
`prepare-data-dirs.sh` creates the fresh `podman_postgres_data/` directory, consistent
with starting fresh. If you need existing data instead, migrate it deliberately
while the old server is stopped; never share data directories between live instances.
The older app launcher still targets the legacy infrastructure files and service
names; this change only updates the independent Podman Compose deployment.

```sh
podman compose --env-file .env -p postgres -f postgres-dockerCompose/compose.yml up -d
podman compose --env-file .env -p postgres -f postgres-dockerCompose/compose.yml ps
```

Connect the native app and DBeaver to `127.0.0.1:5432`, database `market_test`
(the mac-local template) or your configured database name, user `admin` (or your
configured value), with your new password. The Compose fallback without an
explicit `POSTGRES_DB` is `postgres` (the standard maintenance database). The original
PostgreSQL 16 / TimescaleDB 2.15.0 image is retained for compatibility. The VM
selects its image architecture; if a pull fails for ARM64, inspect the image
manifest before selecting another app-compatible tag. Default PostgreSQL memory
tuning is reduced for a 16 GB VM running observability alongside the database.

Check the database and TimescaleDB extension:

```sh
podman compose --env-file .env -p postgres -f postgres-dockerCompose/compose.yml exec postgres \
  sh -c 'psql -U "$POSTGRES_USER" -d "$POSTGRES_DB" -c "SELECT version(); SELECT extname, extversion FROM pg_extension WHERE extname = '\''timescaledb'\'';"'
```

Create additional databases in this same server using your SQL client (for example,
`CREATE DATABASE other_app_db;`). Each application can use its own database and
credentials. `POSTGRES_DB` is an initialization setting; changing it after first
startup does not automatically create another database or rename an existing one.

The application must initialize its schema and rebuild its market history and
account setup on a fresh database. Do not resume trading until it is ready.

### Caddy / Schwab OAuth callback

```sh
podman compose --env-file .env -p stock_trading_caddy -f caddy-dockerCompose/compose.yml up -d
podman compose --env-file .env -p stock_trading_caddy -f caddy-dockerCompose/compose.yml logs --tail=50
```

The default callback remains `https://127.0.0.1:8010/schwab/callback`.
The upstream for the native macOS app is `host.containers.internal:8002`
(the app must be listening on a reachable interface, as configured in its
mac-local profile). Set `OAUTH_UPSTREAM_ACTIVE=app:8000` only for a
containerized application connected to the same network.

Caddy creates a **new** local CA in its Podman data directory. If your browser or
OAuth client does not trust the certificate, export the public root certificate
from this container and deliberately trust it in macOS Keychain Access:

```sh
podman cp schwab_oauth_tls:/data/caddy/pki/authorities/local/root.crt ./caddy-local-root.crt
```

Verify that the certificate is from your local Caddy instance before trusting it;
do not export or share the private key. Do not disable TLS verification.
The callback endpoint must continue to match the registered Schwab redirect URI.

Stop each project independently using its compose file and project name:

```sh
podman compose --env-file .env -p stock_trading_caddy -f caddy-dockerCompose/compose.yml down
podman compose --env-file .env -p postgres -f postgres-dockerCompose/compose.yml down
```

The database and TLS certificate files remain in their host-bound directories. The app launcher is not changed here.

## 8. Redis Runtime + Redis Session

Both Redis services are defined in `redis-dockerCompose/compose.yml` and run
independently within the same Compose project. Their names, ports, Redis image,
persistence policies and health checks match the existing split Docker setup.

| Service | Native macOS endpoint | Persistence | Eviction policy |
| --- | --- | --- | --- |
| redis_runtime | 127.0.0.1:6379 | AOF, fsync every second; host directory | noeviction |
| redis_session | 127.0.0.1:6380 | RDB and AOF disabled; ephemeral /data | volatile-ttl |

The runtime directory is fresh, host-backed Podman storage. There is no reuse of the
old Docker data directory. Session data is intentionally non-persistent.
The eviction policy is retained from the original setup; these Compose files
do not set a Redis maxmemory limit. Monitor memory utilization and plan limits
before running sustained high-volume workloads. The services bind to localhost
by default; this local development configuration is not intended for public exposure.

Stop the existing Docker Redis containers first to avoid host-port conflicts.
From `podman/`, keep the existing `.env`. These services default to the
existing names and ports; optionally add the Redis settings from `.env.example`
if you need to override them.

```sh
podman network exists stock_trading_dbnetwork || podman network create stock_trading_dbnetwork
podman compose --env-file .env -p stock_trading_redis -f redis-dockerCompose/compose.yml up -d
podman compose --env-file .env -p stock_trading_redis -f redis-dockerCompose/compose.yml ps
```

Verify both services:

```sh
podman compose --env-file .env -p stock_trading_redis -f redis-dockerCompose/compose.yml exec redis_runtime redis-cli ping
podman compose --env-file .env -p stock_trading_redis -f redis-dockerCompose/compose.yml exec redis_session redis-cli ping
```

Both should return `PONG`. Existing native application connections remain on
ports 6379 and 6380. A containerized application attached to the shared
network can use `redis_runtime:6379` and `redis_session:6379` (the two
instances have different service names but the same internal Redis port).

Restart runtime or session individually if necessary:

```sh
podman compose --env-file .env -p stock_trading_redis -f redis-dockerCompose/compose.yml restart redis_runtime
podman compose --env-file .env -p stock_trading_redis -f redis-dockerCompose/compose.yml restart redis_session
```

Stop both while retaining the runtime data directory:

```sh
podman compose --env-file .env -p stock_trading_redis -f redis-dockerCompose/compose.yml down
```

Host-bound runtime data survives container deletion; deleting it requires explicitly removing the individual host directory.
