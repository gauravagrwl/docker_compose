# Podman observability for Stock Trading

This directory is independent of `openobserve/` and `stock-trading/`. Existing Docker
Compose deployments, logs, PostgreSQL, Redis and the native application are unchanged.

Choose either stack, or run both to compare results:

| Stack | UI | Storage | Log collector |
| --- | --- | --- | --- |
| ClickHouse + Grafana | http://localhost:3001 | ClickHouse (HTTP 8123, native 9000) | Vector |
| SigNoz | http://localhost:8080 | SigNoz-managed ClickHouse + Keeper + PostgreSQL metadata | Vector → OTLP collector |

Both collectors tail the same three log directories used by OpenObserve, read-only.
Each has its own disk buffer/checkpoints. Initial startup reads historical files from
the beginning; restarting a collector uses its persisted checkpoints. SigNoz applies
its own retention policy; the custom ClickHouse table has a 30-day retention from ingest.
Running both uses additional memory, disk and ingestion capacity.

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

```sh
podman compose -p trading-observability -f compose.yml config --services
podman compose -p trading-observability -f compose.yml up -d
podman compose -p trading-observability -f compose.yml ps
podman compose -p trading-observability -f compose.yml logs --tail=100 vector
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
podman compose -p trading-observability -f compose.yml exec clickhouse \
  sh -c 'clickhouse-client --user "$CLICKHOUSE_USER" --password "$CLICKHOUSE_PASSWORD" --query "SELECT stream, count() FROM observability.trading_logs GROUP BY stream"'
```

The ClickHouse bootstrap runs only for a fresh data volume. Changing passwords or
schema after first startup requires an explicit SQL migration/rotation; do not delete
volumes to apply changes.

## 3. Optional: existing PostgreSQL / TimescaleDB in Grafana

If `market_db` is running on the same Podman machine, Grafana can directly query it
without copying any data. Confirm the existing network (default
`stock_trading_dbnetwork`) exists, then add the override:

```sh
podman compose -p trading-observability -f compose.yml -f compose.postgres.yml up -d
```

In Grafana add a PostgreSQL data source: host `market_db:5432`, database
`market_db`, using a separate read-only PostgreSQL user. If PostgreSQL runs under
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

Install `foundryctl` following the official link above. Install Python 3 and PyYAML
in a virtual environment, then render the deployment. The helper binds every
published port to localhost and joins the ingester to a dedicated Vector network.

From `podman/`:

```sh
podman network exists trading_signoz_ingest || podman network create trading_signoz_ingest
cd signoz
foundryctl forge -f casting.yaml
python3 -m venv .venv
.venv/bin/pip install PyYAML
.venv/bin/python prepare.py
cd pours/deployment
podman compose -p trading-signoz -f compose.local.yaml config --services
podman compose -p trading-signoz -f compose.local.yaml up -d
podman compose -p trading-signoz -f compose.local.yaml ps
cd ../../..
podman compose -p trading-signoz-logs -f compose.signoz-vector.yml up -d
podman compose -p trading-signoz-logs -f compose.signoz-vector.yml logs --tail=100 vector
```

Visit http://localhost:8080, create your initial SigNoz account, then open Logs.
Filter by the `stream`, `application`, `symbol` or `trading_signal_id` attributes.
The default local OTLP ports are 4317 and 4318. Vector sends logs to the collector
over the private `trading_signoz_ingest` Podman network using OTLP/HTTP.
The SigNoz storage is not shared with the analytics ClickHouse container.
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
`vector/container-logs.yml` to match your actual app container names; monitoring
containers are intentionally excluded to avoid ingesting their own logs.

```sh
podman compose -p trading-observability -f compose.yml -f compose.container-logs.yml up -d
# Or use the same override with compose.signoz-vector.yml and project trading-signoz-logs.
```

Avoid collecting the same events from stdout and files if the application writes both.

## 6. Stop/restart independently

```sh
podman compose -p trading-observability -f compose.yml down
podman compose -p trading-signoz-logs -f compose.signoz-vector.yml down
(cd signoz/pours/deployment && podman compose -p trading-signoz -f compose.local.yaml down)
```

These commands keep named data volumes. Never add `-v` unless you intend to
delete the collected data. For stacks started with overrides, use the same file list.

## Validation and troubleshooting

```sh
podman compose -p trading-observability -f compose.yml run --rm --no-deps vector validate --skip-healthchecks --config-dir /etc/vector/conf.d
podman compose -p trading-signoz-logs -f compose.signoz-vector.yml run --rm vector validate --skip-healthchecks --config-dir /etc/vector/conf.d
```

These commands validate the exact Vector version and config on your machine.
The committed YAML and bootstrap/helper scripts were statically checked; live
startup and log ingestion have not been tested on your Podman machine.
