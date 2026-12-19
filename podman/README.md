# Podman services for Stock Trading

Local macOS infrastructure. PostgreSQL, Redis and Caddy are independent projects;
ClickHouse, Grafana, Vector and the optional SigNoz stack are grouped under
`observability-dockerCompose/`. The original Docker configuration in
`stock-trading/` and `openobserve/` is unchanged.

## Contents

- [Service overview](#1-service-overview)
- [One-time Podman setup](#2-one-time-podman-setup)
- [PostgreSQL / TimescaleDB](#3-postgresql--timescaledb)
- [Redis Runtime and Redis Session](#4-redis-runtime-and-redis-session)
- [Caddy / Schwab OAuth TLS](#5-caddy--schwab-oauth-tls)
- [ClickHouse + Grafana + Vector](#6-clickhouse--grafana--vector-observability)
- [Optional SigNoz stack](#7-optional-signoz-stack)
- [Daily operations](#8-daily-operations)
- [Troubleshooting](#9-troubleshooting)

## 1. Service overview

| Project (`-p`) | Compose file (relative to `podman/`) | Containers / host endpoints |
| --- | --- | --- |
| postgres | postgres-dockerCompose/compose.yml | postgres — 127.0.0.1:5432 |
| stock_trading_redis | redis-dockerCompose/compose.yml | redis_runtime — 127.0.0.1:6379; redis_session — 127.0.0.1:6380 |
| stock_trading_caddy | caddy-dockerCompose/compose.yml | schwab_oauth_tls — https://127.0.0.1:8010 |
| trading-observability | observability-dockerCompose/compose.yml | ClickHouse — 8123 (HTTP), 9000 (native); Grafana — 3001; Vector — internal |
| trading-signoz | observability-dockerCompose/signoz/pours/deployment/compose.local.yaml (generated) | SigNoz — 8080; OTLP — 4317, 4318; internal storage |
| trading-signoz-logs | observability-dockerCompose/signoz/compose.vector.yml | Separate Vector collector — internal |

Default published ports in the committed service Compose files are loopback-only. The FastAPI application continues to run
natively at `http://127.0.0.1:8002` in the mac-local profile.

```text
podman/
├── .env.example
├── .env                       # local only; not tracked
├── prepare-data-dirs.sh
├── README.md
├── postgres-dockerCompose/
│   └── compose.yml
├── redis-dockerCompose/
│   └── compose.yml
├── caddy-dockerCompose/
│   ├── compose.yml
│   └── Caddyfile
└── observability-dockerCompose/
    ├── compose.yml
    ├── compose.grafana-postgres.yml
    ├── compose.container-logs.yml
    ├── clickhouse/init.sh
    ├── grafana/datasources.yml
    ├── vector/                # shared file input, container input and ClickHouse output
    └── signoz/
        ├── casting.yaml
        ├── prepare.py
        ├── compose.vector.yml
        ├── compose.container-logs.yml
        └── vector/signoz.yml
```

## 2. One-time Podman setup

For the Apple M2 Max MacBook with 32 GB RAM, start with 6 CPUs, 16 GB RAM and a
100 GB machine disk. This is a starting allocation, not a guaranteed capacity
for all workloads. If running both observability stacks, monitor memory and disk.
Container images and the VM also consume disk space; host-bound data lives under
the configured macOS data root instead.

Install [Podman Desktop](https://podman-desktop.io/downloads) (ARM64) and the
Compose provider. Kubernetes/kubectl and AI Lab are not required. In Podman
Desktop create a machine with the resource values above, leaving custom image
path/URL blank, or use the CLI **only if no machine exists**:

```sh
podman machine list
# If no machine exists:
podman machine init --cpus 6 --memory 16384 --disk-size 100
# If the machine exists but is stopped:
podman machine start
podman machine list
podman info
podman compose version
```

The Podman machine and Docker Desktop are separate engines. Podman Desktop
may display both engines' containers, including duplicate Docker contexts.
If Docker still owns `/var/run/docker.sock`, do not delete or relink that socket
while Docker is in use. Use `podman compose` rather than plain `docker compose`
to target the Podman engine.

### Shared local configuration

From the repository root, pull the current files and then work from `podman/`
for all service commands in this guide, unless a command explicitly changes
directory:

```sh
git pull
cd podman
test -f .env || cp .env.example .env
chmod 600 .env
```

If `.env` already exists, merge missing settings from
[`.env.example`](.env.example) rather than overwriting it. Keep all passwords only
in the local file; Git ignores it. There is one shared `.env`, so every committed
Compose command explicitly passes `--env-file .env`.

| Variable | What to set |
| --- | --- |
| POSTGRES_USER | Same username as the native app's DB_USER (the template defaults to admin) |
| POSTGRES_PASSWORD | Same password as the native app's DB_PASSWORD |
| POSTGRES_DB | market_test, matching the mac-local DB_NAME; other profiles can choose another DB |
| CLICKHOUSE_ADMIN_PASSWORD | Separate strong ClickHouse SQL administrator password |
| CLICKHOUSE_VECTOR_PASSWORD | At least 32 hexadecimal characters |
| CLICKHOUSE_GRAFANA_PASSWORD | At least 32 hexadecimal characters |
| GRAFANA_ADMIN_PASSWORD | Your Grafana UI password (login user admin) |
| DOCKER_DATA_ROOT | /Users/gauravagrwl/Documents/lab/docker_data |
| TRADING_NETWORK_NAME | stock_trading_dbnetwork |

Generate secure passwords locally:

```sh
openssl rand -hex 24
```

Run separately for each required random password. The two ClickHouse service
passwords must meet the hexadecimal requirement in the initialization script;
they are used automatically by Vector/Grafana and need not be memorized.
SigNoz has its own account setup in the UI. Redis retains the existing
loopback-only, local development configuration without application-level
passwords; do not publish its ports to untrusted networks.

### Persistent data and log directories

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
└── podman_signoz_data/       # generated SigNoz volume subdirectories
```

Prepare all directories before starting the services:

```sh
sh prepare-data-dirs.sh
```

The script creates missing directories with `mkdir -p` and does not delete
existing data. The `podman_` prefix keeps old Docker data folders separate.
For a custom data root, set the same path in `.env`, pass it explicitly to
`sh prepare-data-dirs.sh /your/data/root`, and pass it to the SigNoz generator
(see section 7). The shell helper does not automatically read `.env`. Substitute the actual machine name in the command below if you created a machine with a custom name.
Check the default path is visible in the VM:

```sh
podman machine ssh podman-machine-default ls -ld /Users/gauravagrwl/Documents/lab/docker_data
```

Vector reads the existing application log directories **read-only**:

| Variable | Stream | Path |
| --- | --- | --- |
| STOCK_TRADING_LOGS | stock_trading | /Users/gauravagrwl/Documents/lab/docker_data/stock_trading_logs |
| STOCK_TRADING_LOCAL_LOGS | stock_trading_local | /Users/gauravagrwl/Documents/lab/git_lab/gauravagrwl/stock_trading/logs |
| PERCENT_APP_LOGS | percent_local | /Users/gauravagrwl/Documents/lab/logs/percent_app_log |

Confirm these three input directories exist before starting Vector. If the default
paths do not exist yet, create them without overwriting any existing logs:

```sh
mkdir -p /Users/gauravagrwl/Documents/lab/docker_data/stock_trading_logs
mkdir -p /Users/gauravagrwl/Documents/lab/git_lab/gauravagrwl/stock_trading/logs
mkdir -p /Users/gauravagrwl/Documents/lab/logs/percent_app_log
```

Use the configured paths instead if customized. These directories are
separate from Vector's persistent checkpoints and disk buffers. Never log broker
credentials or tokens; both observability stacks ingest the original messages.

### Shared network

Create once (use the actual value of `TRADING_NETWORK_NAME` if customized):

```sh
podman network exists stock_trading_dbnetwork || podman network create stock_trading_dbnetwork
podman network ls
```

### Switching from Docker / older Podman configuration

Stop the trading app and the old infrastructure before starting replacements
on the same ports. Inspect Docker and Podman containers separately:

```sh
docker context ls
docker --context desktop-linux ps
podman ps -a
```

If Docker Desktop still hosts the old containers, stop the relevant ones there
(the command assumes those exact names are present and the desktop-linux
context is Docker Desktop):

```sh
docker --context desktop-linux stop market_db redis_runtime redis_session schwab_oauth_tls
```

If the earlier Podman `market_db` container is running, stop it to release 5432:

```sh
podman stop market_db
```

Only run stop commands for containers that exist and after stopping active
trading. Starting fresh means previous database transactions, signals,
configurations and cached sessions are not carried forward. Old Docker data,
the old `podman_market_db_data/` folder, and prior Podman engine volumes are not
automatically migrated or deleted. Do not reuse a live database's data directory
with another server. Uninstall Docker Desktop only after the required Podman
services and application work independently and you have decided the old data
is no longer needed.

## 3. PostgreSQL / TimescaleDB

Start the generic PostgreSQL instance:

```sh
podman compose --env-file .env -p postgres -f postgres-dockerCompose/compose.yml up -d
podman compose --env-file .env -p postgres -f postgres-dockerCompose/compose.yml ps
podman logs --tail=50 postgres
```

The server/container/project name is `postgres`, independent of database names.
The native app connects to `127.0.0.1:5432`; containerized clients on the shared
network can use `postgres:5432`. A temporary `market_db` network alias is kept
for older containerized clients. It does not rename a database.

### Test from the terminal

```sh
podman exec postgres sh -c 'pg_isready -U "$POSTGRES_USER" -d "$POSTGRES_DB"'
podman exec postgres sh -c 'PGPASSWORD="$POSTGRES_PASSWORD" psql -h 127.0.0.1 -U "$POSTGRES_USER" -d "$POSTGRES_DB" -c "SELECT current_database(), current_user, version();"'
podman exec postgres sh -c 'PGPASSWORD="$POSTGRES_PASSWORD" psql -h 127.0.0.1 -U "$POSTGRES_USER" -d "$POSTGRES_DB" -c "\\dx timescaledb"'
podman exec postgres sh -c 'psql -U "$POSTGRES_USER" -d postgres -c "SELECT datname FROM pg_database WHERE NOT datistemplate ORDER BY datname;"'
```

`pg_isready` checks server readiness, while the TCP `psql` query verifies
authentication and SQL execution. DBeaver also verifies the published macOS port.

### Test using DBeaver

| Setting | Value |
| --- | --- |
| Driver | PostgreSQL |
| Host | 127.0.0.1 |
| Port | 5432 |
| Database | market_test (or the configured POSTGRES_DB) |
| Username | POSTGRES_USER from .env |
| Password | POSTGRES_PASSWORD from .env |

Click **Test Connection**, then execute in the selected application database:

```sql
SELECT current_database(), current_user, version();

SELECT extname, extversion
FROM pg_extension
WHERE extname = 'timescaledb';

SELECT datname
FROM pg_database
WHERE datistemplate = false
ORDER BY datname;
```

Expected for this image: PostgreSQL 16, ARM64 on Apple Silicon,
TimescaleDB 2.15.0 in `market_test`. The user reported a successful test
of PostgreSQL 16.2 (aarch64), the `market_test` and `postgres` databases,
and TimescaleDB 2.15.0 in the application database. The validated username is
whatever is configured locally, not necessarily the template's `admin`.

### Multiple databases

Create other databases in the same PostgreSQL instance using DBeaver or SQL:

```sql
-- Run separately, outside a transaction:
CREATE DATABASE other_app_db;
```

Connect to the new database and enable TimescaleDB if required and authorized:

```sql
CREATE EXTENSION IF NOT EXISTS timescaledb;
```

`POSTGRES_DB` creates the initial application database only at initialization.
Changing it on an existing data directory does not automatically create/rename a
database. The default without this variable is `postgres` (maintenance DB).
Use separate least-privilege users/databases for independent applications.
Changing POSTGRES_PASSWORD on an existing database also requires SQL role
password rotation, not only an environment edit.

## 4. Redis Runtime and Redis Session

One Compose project, two independent Redis servers:

| Service | Native host port | Persistence | Eviction policy |
| --- | --- | --- | --- |
| redis_runtime | 6379 | AOF enabled; fsync every second; host data directory | noeviction |
| redis_session | 6380 | RDB and AOF disabled; temporary /data | volatile-ttl |

Runtime serves the market-data hot store, Redis Streams and trading state.
Session serves application sessions and OAuth state. No Redis maxmemory limit
is currently set; review actual utilization and stream retention before sustained
high-volume trading. AOF is independent of Streams and does not guarantee zero
data loss on a crash.

```sh
podman compose --env-file .env -p stock_trading_redis -f redis-dockerCompose/compose.yml up -d
podman compose --env-file .env -p stock_trading_redis -f redis-dockerCompose/compose.yml ps
podman exec redis_runtime redis-cli ping
podman exec redis_session redis-cli ping
```

Both PINGs should return `PONG`. Verify configuration and host ports without
changing Redis data:

```sh
podman exec redis_runtime redis-cli CONFIG GET appendonly appendfsync maxmemory-policy
podman exec redis_session redis-cli CONFIG GET appendonly save maxmemory-policy
podman exec redis_runtime redis-cli INFO persistence
nc -vz 127.0.0.1 6379
nc -vz 127.0.0.1 6380
```

The native endpoints remain `redis://127.0.0.1:6379/0` and
`redis://127.0.0.1:6380/0`. Containers using the shared network use
`redis_runtime:6379` and `redis_session:6379` respectively.

## 5. Caddy / Schwab OAuth TLS

```sh
podman compose --env-file .env -p stock_trading_caddy -f caddy-dockerCompose/compose.yml up -d
podman compose --env-file .env -p stock_trading_caddy -f caddy-dockerCompose/compose.yml ps
podman logs --tail=50 schwab_oauth_tls
podman exec schwab_oauth_tls caddy validate --config /etc/caddy/Caddyfile --adapter caddyfile
```

The existing registered callback URL remains
`https://127.0.0.1:8010/schwab/callback`. Caddy reverse-proxies only that path
to `host.containers.internal:8002` for the native macOS FastAPI app.
The app must listen on a reachable interface (the mac-local profile binds
`0.0.0.0:8002`). For a containerized app on the same network, change
`OAUTH_UPSTREAM_ACTIVE` to `app:8000` instead. Do not change the broker's
registered redirect URI unless deliberately reconfiguring OAuth.

A fresh Caddy data directory means a new local certificate authority. Test
TLS using **only the exported public root certificate**:

```sh
podman cp schwab_oauth_tls:/data/caddy/pki/authorities/local/root.crt ./caddy-local-root.crt
curl --cacert ./caddy-local-root.crt -sS -o /dev/null -w 'TLS/HTTP status: %{http_code}\n' https://127.0.0.1:8010/
```

Run after the certificate has been generated. This tests the TLS listener
without invoking an actual OAuth callback or sending a broker code.
Verify the certificate belongs to your local Caddy instance; if needed,
import the public CA into macOS Keychain Access and trust it deliberately.
Do not disable TLS verification or export the CA private key. The full OAuth
flow requires the application to be running and an authorized Schwab account.

## 6. ClickHouse + Grafana + Vector observability

The three containers form one Compose project. The log pipeline is
application files → Vector → ClickHouse → Grafana.

```sh
podman compose --env-file .env -p trading-observability -f observability-dockerCompose/compose.yml config --services
podman compose --env-file .env -p trading-observability -f observability-dockerCompose/compose.yml up -d
podman compose --env-file .env -p trading-observability -f observability-dockerCompose/compose.yml ps
podman compose --env-file .env -p trading-observability -f observability-dockerCompose/compose.yml logs --tail=100 vector
```

If the old root-level Compose file or old engine-managed volumes were used,
keep the same project name and recreate the containers to refresh mounts:

```sh
podman compose --env-file .env -p trading-observability -f observability-dockerCompose/compose.yml up -d --force-recreate
```

If using overrides, retain the same full file list. The new host directories
start fresh; previous named-volume logs, Grafana preferences and Vector
checkpoints are not copied or deleted. Vector will read the input files from
the beginning on the first run and retain checkpoints on subsequent restarts.

### Grafana UI and ClickHouse DBeaver connection

- Grafana: [http://localhost:3001](http://localhost:3001), user `admin`,
  password `GRAFANA_ADMIN_PASSWORD`.
- In Grafana **Explore**, select the provisioned **Trading Logs (ClickHouse)**
  data source and set the time range to cover the ingested logs.

| ClickHouse client setting | Value |
| --- | --- |
| Host | 127.0.0.1 |
| HTTP port | 8123 |
| Native port | 9000 |
| Database | observability |
| Administrator | observability_admin |
| Password | CLICKHOUSE_ADMIN_PASSWORD |

The ClickHouse administrator can create tables/views in the observability
database. Grafana's provisioned `grafana_reader` is read-only, and
`vector_writer` has log INSERT privileges only.

Check ingestion:

```sh
podman compose --env-file .env -p trading-observability -f observability-dockerCompose/compose.yml exec clickhouse \
  sh -c 'clickhouse-client --user "$CLICKHOUSE_USER" --password "$CLICKHOUSE_PASSWORD" --query "SELECT stream, count() FROM observability.trading_logs GROUP BY stream"'
```

Query one trading signal and search for failed BUYs:

```sql
SELECT event_time, stream, level, strategy_name, symbol, event_type, message
FROM observability.trading_logs
WHERE trading_signal_id = 33
ORDER BY event_time;

SELECT event_time, application, symbol, message, raw_json
FROM observability.trading_logs
WHERE level IN ('ERROR', 'CRITICAL')
   OR positionCaseInsensitive(message, 'BUY_SIGNAL_FAILED') > 0
ORDER BY event_time DESC
LIMIT 100;
```

Create a reusable view (run through the administrative SQL client, not the
read-only Grafana data source):

```sql
CREATE VIEW IF NOT EXISTS observability.buy_signal_errors AS
SELECT *
FROM observability.trading_logs
WHERE positionCaseInsensitive(message, 'BUY_SIGNAL_FAILED') > 0;
```

The full original log line is in `raw_json`. Use ClickHouse JSON functions
for fields not projected into dedicated columns. The application timestamp is
preferred when parseable; the source timestamp is the fallback. Numeric
`_timestamp` is interpreted as epoch microseconds.

### Log retention

The current committed ClickHouse bootstrap uses **30 days from ingestion**.
The desired 15-day observability retention has not yet been applied to the
Compose/bootstrap configuration. For an already initialized ClickHouse table,
the administrator can change its TTL to 15 days with:

```sql
ALTER TABLE observability.trading_logs
MODIFY TTL toDateTime(ingested_at) + INTERVAL 15 DAY DELETE;
```

Only run this if you intend to expire older log rows; TTL cleanup is asynchronous.
A fresh bootstrap still uses the committed default until the initialization
script is changed. SigNoz has its own retention; do not change PostgreSQL
market history or backtesting data for observability retention.

### Optional: Grafana PostgreSQL data source

Attach Grafana to the existing trading network, without copying any data:

```sh
podman compose --env-file .env -p trading-observability -f observability-dockerCompose/compose.yml -f observability-dockerCompose/compose.grafana-postgres.yml up -d
```

In Grafana add a PostgreSQL data source with host `postgres:5432`, database
`market_test` (or the selected database), and a separate read-only PostgreSQL
user. Configure SSL according to your local server settings. SigNoz is for
telemetry; it is not a replacement for arbitrary Grafana SQL data sources.

## 7. Optional SigNoz stack

SigNoz has its own ClickHouse, Keeper, collector and metadata database.
It must not share the standalone ClickHouse analytics storage. Both
observability stacks consume the same read-only file input and have separate
checkpoints. Running both duplicates ingestion and consumes extra resources.

The selected [SigNoz Foundry installation](https://signoz.io/docs/install/docker/)
generates the official Compose deployment locally. Podman is a best-effort
Compose-compatible deployment; live startup has not been verified. Install
`foundryctl` following the official documentation and have Python 3 available.
The local helper maps ports to loopback, maps generated persistent volumes to
`podman_signoz_data/`, and attaches the ingester to `trading_signoz_ingest`.

Run from `podman/`:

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

For a custom data root, use
`.venv/bin/python prepare.py --data-root /your/data/root` when in the SigNoz
folder, instead of the default helper invocation.

Open [http://localhost:8080](http://localhost:8080), create the initial account,
and inspect Logs. Filter by `stream`, `application`, `symbol` or
`trading_signal_id`. OTLP/HTTP goes over the private network to the ingester
on port 4318. Do not enable the Vector feeder until the collector is ready.
Retain the generated lock/config; if Foundry service layouts or Compose
prerequisites change, inspect the generated file and errors before deploying.

### Optional: Podman container stdout

This override gives Vector access to the Docker-compatible Podman engine
socket. A read-only bind does **not** make the API read-only. Enable only if
required; the three application file log sources do not need it. Find the socket
inside the machine using `podman machine ssh` (rootless commonly
`/run/user/<uid>/podman/podman.sock`; rootful `/run/podman/podman.sock`).
Set `PODMAN_SOCKET` in `.env` to the correct guest socket path. Configure the
include prefixes in `observability-dockerCompose/vector/container-logs.yml`
to match the app's container names (the monitoring containers are intentionally
excluded). Avoid duplicate collection from stdout and files.

```sh
# ClickHouse Vector:
podman compose --env-file .env -p trading-observability -f observability-dockerCompose/compose.yml -f observability-dockerCompose/compose.container-logs.yml up -d
# SigNoz Vector:
podman compose --env-file .env -p trading-signoz-logs -f observability-dockerCompose/signoz/compose.vector.yml -f observability-dockerCompose/signoz/compose.container-logs.yml up -d
```

If also using the Grafana PostgreSQL override, pass all applicable files in
the same invocation, not separate conflicting invocations.

## 8. Daily operations

### Start the core infrastructure

Once initial setup, old-port shutdown and validation are complete, ensure the
Podman machine is running (`podman machine list`; if stopped, `podman machine start`). Start the
core services in this order from `podman/`:

```sh
sh prepare-data-dirs.sh
podman network exists stock_trading_dbnetwork || podman network create stock_trading_dbnetwork
podman compose --env-file .env -p postgres -f postgres-dockerCompose/compose.yml up -d
podman compose --env-file .env -p stock_trading_redis -f redis-dockerCompose/compose.yml up -d
podman compose --env-file .env -p stock_trading_caddy -f caddy-dockerCompose/compose.yml up -d
podman compose --env-file .env -p trading-observability -f observability-dockerCompose/compose.yml up -d
podman ps
```

Start SigNoz separately only when needed. Check PostgreSQL and both Redis
instances before starting FastAPI.

**Application integration:** The native app can use the same localhost endpoints.
The existing `scripts/start.py` launcher in the reviewed application code still manages the old infrastructure Compose
locations/service names; changing `CONTAINER_ENGINE=podman` alone does not
select these newly organized files. Do not use that launcher to recreate the
legacy stack inadvertently. Update or decouple the launcher before using it
with this independently managed infrastructure. The existing FastAPI lifespan
already verifies PostgreSQL with SELECT 1 and pings both Redis instances;
connection failures prevent startup. Caddy is required for OAuth, not checked
as an application startup dependency. For a fresh database, complete schema,
account setup, symbol sync, daily update and backtesting/readiness checks
before resuming trading.

### Check status, logs, resource usage and storage

```sh
podman ps -a
podman stats --no-stream
podman system df
podman network ls
podman logs --tail=100 postgres
podman logs --tail=100 redis_runtime
podman logs --tail=100 redis_session
podman logs --tail=100 schwab_oauth_tls
podman compose --env-file .env -p trading-observability -f observability-dockerCompose/compose.yml logs --tail=100 clickhouse grafana vector
podman inspect postgres --format '{{range .Mounts}}{{println .Source "->" .Destination}}{{end}}'
du -sh /Users/gauravagrwl/Documents/lab/docker_data/podman_*
```

### Restart individual services

```sh
podman compose --env-file .env -p postgres -f postgres-dockerCompose/compose.yml restart postgres
podman compose --env-file .env -p stock_trading_redis -f redis-dockerCompose/compose.yml restart redis_runtime
podman compose --env-file .env -p stock_trading_redis -f redis-dockerCompose/compose.yml restart redis_session
podman compose --env-file .env -p stock_trading_caddy -f caddy-dockerCompose/compose.yml restart schwab_oauth_tls
podman compose --env-file .env -p trading-observability -f observability-dockerCompose/compose.yml restart vector
podman compose --env-file .env -p trading-signoz-logs -f observability-dockerCompose/signoz/compose.vector.yml restart vector
```

Restarting Redis Session discards active session data. Stop or pause relevant
application activity before restarting dependencies. To apply updated
environment/image/config mount settings, use the appropriate matching Compose
command with `up -d --force-recreate` instead of just restart. Reuse the same
project names.

### Stop or remove containers (keep data)

After stopping the native app, use the same Compose file and project used on
startup. If using overrides, include them too. Only run SigNoz commands
if it was deployed.

```sh
podman compose --env-file .env -p trading-signoz-logs -f observability-dockerCompose/signoz/compose.vector.yml down
(cd observability-dockerCompose/signoz/pours/deployment && podman compose -p trading-signoz -f compose.local.yaml down)
podman compose --env-file .env -p trading-observability -f observability-dockerCompose/compose.yml down
podman compose --env-file .env -p stock_trading_caddy -f caddy-dockerCompose/compose.yml down
podman compose --env-file .env -p stock_trading_redis -f redis-dockerCompose/compose.yml down
podman compose --env-file .env -p postgres -f postgres-dockerCompose/compose.yml down
```

Host-bound service data survives container removal, including `down -v`.
Avoid unnecessary volume-deletion flags. To reset an initialized database or
other service intentionally, stop the project, verify the exact individual host
data directory and decide whether its contents can be removed. Never remove
the common data root or an old Docker directory to reset a Podman service.
Session Redis is ephemeral by design.

When all services are stopped:

```sh
podman machine stop
```

## 9. Troubleshooting

| Symptom | Check |
| --- | --- |
| Podman machine missing/offline | podman machine list; start existing machine |
| Docker socket compatibility warning | Docker Desktop may own the default socket; use podman compose and keep Docker socket untouched until migration |
| Host port already in use | Check Docker/Podman containers and macOS listeners with lsof -nP -iTCP:5432 -sTCP:LISTEN (substitute affected port) |
| Missing source directories | Run prepare-data-dirs.sh and check visibility inside the machine; verify log sources separately |
| Permission denied | Inspect the exact affected directory, container user and VM host mount. Do not recursively chmod/chown the shared data root |
| PostgreSQL authentication or database missing | Verify local POSTGRES_USER/PASSWORD/DB against native app DB settings; for initialized data use SQL role/database management |
| Redis connection refused | Verify both PING commands and macOS ports 6379 and 6380 |
| Caddy certificate error | Export and verify the new local public root CA; trust it appropriately in Keychain |
| Caddy 502 on OAuth callback | Verify native app is running on reachable port 8002, correct upstream, and actual callback URI |
| Grafana login fails | Password is persisted after first initialization; use Grafana CLI reset below |
| Vector no logs | Check Vector logs, input directory paths, file glob coverage, time range, and ClickHouse ingestion count |
| SigNoz startup errors | Check generated Compose, dependency health, ports, private network and resource usage; Podman is best-effort |

### Validate Vector configuration

```sh
podman compose --env-file .env -p trading-observability -f observability-dockerCompose/compose.yml run --rm --no-deps vector validate --skip-healthchecks --config-dir /etc/vector/conf.d
podman compose --env-file .env -p trading-signoz-logs -f observability-dockerCompose/signoz/compose.vector.yml run --rm vector validate --skip-healthchecks --config-dir /etc/vector/conf.d
```

### Changing passwords after initialization

The shared `.env` supplies initial passwords, but existing PostgreSQL users,
Grafana administrator, and ClickHouse SQL service users persist in storage.
Changing environment settings alone does not rotate every database account.

For Grafana, after changing `GRAFANA_ADMIN_PASSWORD` in `.env` and recreating
the Grafana container with the updated configuration:

```sh
podman compose --env-file .env -p trading-observability -f observability-dockerCompose/compose.yml exec grafana \
  sh -c 'printf "%s\n" "$GF_SECURITY_ADMIN_PASSWORD" | grafana cli admin reset-admin-password --password-from-stdin'
```

For ClickHouse, coordinate the admin password from the container environment
and rotate the persisted `vector_writer` and `grafana_reader` passwords with
`ALTER USER` as the administrator, then recreate their consumers with matching
new values. For PostgreSQL, rotate the role password through its SQL client and
update the application password accordingly. Do not delete data directories
just to rotate credentials.

## Validation status

- PostgreSQL 16.2 aarch64 and TimescaleDB 2.15.0 in `market_test` were verified
  in the user's reported DBeaver output.
- Compose paths, configuration, helper syntax and generated-volume logic were
  statically checked. Redis, Caddy, Grafana/ClickHouse log ingestion and SigNoz
  still require live verification on the Mac after these changes.
