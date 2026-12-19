# Stock Trading infrastructure (Docker or Podman)

Independent Compose projects. App container remains in the [stock_trading](https://github.com/gauravagrwl/stock_trading) repository.

| Compose file | Project name (`-p`) | Container |
|---|---|---|
| market-db.yml | stock_trading_market_db | market_db |
| redis-runtime.yml | stock_trading_redis_runtime | redis_runtime |
| redis-session.yml | stock_trading_redis_session | redis_session |
| caddy.yml | stock_trading_caddy | schwab_oauth_tls |

All use the same external network (`TRADING_NETWORK_NAME`, default
`stock_trading_dbnetwork`). Volume names and DB/Redis host paths are retained.
Session Redis intentionally has no persistence. Caddy has its own named volume.

## Safe migration

Stop trading and gracefully stop the old combined deployment before starting
these containers. Never point two PostgreSQL or Redis instances at the same
data directories. Back up the DB, runtime Redis and Caddy certificate data first.
Docker and Podman have separate engines, networks and named-volume stores:
switching engines does not automatically migrate data or certificate trust.
On macOS, ensure the Podman machine can access the chosen data root, and verify
ownership/permissions before reusing existing database files. Use a DB backup
and restore if direct migration is unsuitable. Do not run the older
`timescaledb-dockerCompose/docker-compose-timescale.yml` alongside this stack.

## Start services independently

From this directory, copy `.env.example` to `.env` and use the **same**
data root, database credentials, and callback settings as the app profile.
Do not commit the local `.env`. (Alternatively, use the Stock Trading
launcher, which passes its existing resolved profile.)

```bash
set -a; . ./.env; set +a  # shell-compatible local file
podman network create stock_trading_dbnetwork   # once, if not already present
mkdir -p "$DOCKER_DATA_ROOT/market_db_data" "$DOCKER_DATA_ROOT/redis_runtime_data"
podman compose --env-file .env -p stock_trading_market_db -f market-db.yml up -d
podman compose --env-file .env -p stock_trading_redis_runtime -f redis-runtime.yml up -d
podman compose --env-file .env -p stock_trading_redis_session -f redis-session.yml up -d
podman compose --env-file .env -p stock_trading_caddy -f caddy.yml up -d
```

Export DOCKER_DATA_ROOT from your local configuration before running mkdir.
For Docker, replace `podman` with `docker`. If using a non-default network,
create the name specified in your local configuration.

Use the same project and file with `ps`, `logs`, `restart` or `down` to
manage an individual service. Never use `down -v` when retaining data.

For native macOS, configure Caddy upstream `host.containers.internal:8002`
(Podman) or `host.docker.internal:8002` (Docker); for the containerized
application, use `app:8000` on the shared network. Trust the Caddy CA in your
browser if switching to a new certificate volume.

In split mode, the app launcher starts/checks infrastructure by independent Compose project
and starts the app separately using `docker-compose-app.yml`. The original `docker-compose.yml` in stock_trading is still available unchanged for legacy all-in-one Docker startup. No broker credentials live in this repository.
