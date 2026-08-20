#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."

docker compose down -v
docker rm -f postgres17 clickhouse_server cratedb cedardb_server 2>/dev/null || true

if [ "${1:-}" = "--purge-data" ]; then
  echo "==> Purging downloaded dataset..."
  sudo rm -f data/pp-complete.csv data/pp-2023.csv
fi

echo "==> Teardown complete."
