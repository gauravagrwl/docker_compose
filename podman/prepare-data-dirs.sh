#!/bin/sh
# Prepare only fresh, per-service Podman data paths on the existing macOS disk.
set -eu

root=${1:-${DOCKER_DATA_ROOT:-/Users/gauravagrwl/Documents/lab/docker_data}}
case "$root" in
  /*) ;;
  *) echo "Data root must be an absolute path" >&2; exit 1 ;;
esac

for dir in \
  podman_postgres_data podman_redis_runtime_data \
  podman_caddy_data podman_caddy_config \
  podman_clickhouse_data podman_clickhouse_server_logs \
  podman_grafana_data podman_vector_data podman_vector_signoz_data \
  podman_signoz_data container_logs
do
  if [ -L "$root/$dir" ]; then
    echo "Refusing symlink data directory: $root/$dir" >&2
    exit 1
  fi
  mkdir -p "$root/$dir"
done
printf 'Podman data directories ready under %s\n' "$root"
