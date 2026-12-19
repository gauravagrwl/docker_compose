#!/bin/sh
# The official ClickHouse entrypoint sources non-executable init scripts on a new data volume.
# Restrict passwords interpolated into SQL to hex to avoid quoting/injection issues.
(
  set -eu
  for password in "$CLICKHOUSE_VECTOR_PASSWORD" "$CLICKHOUSE_GRAFANA_PASSWORD"; do
    case "$password" in
      ''|*[!0-9a-fA-F]*) echo "Use hex passwords (openssl rand -hex 24)" >&2; exit 1 ;;
    esac
    if [ "${#password}" -lt 32 ]; then
      echo "Use at least 32 hex characters for ClickHouse service passwords" >&2
      exit 1
    fi
  done

  clickhouse-client --user "$CLICKHOUSE_USER" --password "$CLICKHOUSE_PASSWORD" --multiquery <<SQL
CREATE DATABASE IF NOT EXISTS observability;

CREATE TABLE IF NOT EXISTS observability.trading_logs
(
    event_time DateTime64(6, 'UTC'),
    ingested_at DateTime64(6, 'UTC') DEFAULT now64(6),
    application LowCardinality(String),
    stream LowCardinality(String),
    log_source LowCardinality(String),
    level LowCardinality(String),
    message String,
    logger String,
    event_type String,
    trading_signal_id Nullable(Int64),
    user_id Nullable(Int64),
    provider_account_id Nullable(Int64),
    provider LowCardinality(String),
    strategy_name LowCardinality(String),
    symbol LowCardinality(String),
    file String,
    raw_json String
)
ENGINE = MergeTree
PARTITION BY toYYYYMM(event_time)
ORDER BY (application, event_time, stream)
TTL toDateTime(ingested_at) + INTERVAL 30 DAY DELETE;

CREATE USER IF NOT EXISTS vector_writer IDENTIFIED WITH sha256_password BY '$CLICKHOUSE_VECTOR_PASSWORD';
CREATE USER IF NOT EXISTS grafana_reader IDENTIFIED WITH sha256_password BY '$CLICKHOUSE_GRAFANA_PASSWORD';
GRANT INSERT ON observability.trading_logs TO vector_writer;
GRANT SELECT ON observability.* TO grafana_reader;
CREATE SETTINGS PROFILE IF NOT EXISTS grafana_reader_profile
SETTINGS readonly = 1, max_execution_time CHANGEABLE_IN_READONLY TO grafana_reader;
SQL
)
