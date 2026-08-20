#!/usr/bin/env bash
set -euo pipefail

DATA_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/data"
CSV_FILENAME="pp-complete.csv"
CSV_PATH="${DATA_DIR}/${CSV_FILENAME}"
MIN_EXPECTED_ROWS=20000000
MIN_BYTES=3000000000

PRIMARY_URL="http://prod1.publicdata.landregistry.gov.uk.s3-website-eu-west-1.amazonaws.com/${CSV_FILENAME}"
FALLBACK_URL="http://prod.publicdata.landregistry.gov.uk.s3-website-eu-west-1.amazonaws.com/${CSV_FILENAME}"

log()  { echo "==> $*"; }
fail() { echo "!! ERROR: $*" >&2; exit 1; }

download_dataset() {
  mkdir -p "${DATA_DIR}"
  if [ -f "${CSV_PATH}" ]; then
    local existing_size
    existing_size=$(stat -c%s "${CSV_PATH}" 2>/dev/null || stat -f%z "${CSV_PATH}")
    if [ "${existing_size}" -ge "${MIN_BYTES}" ]; then
      log "Dataset already present (${existing_size} bytes) — skipping download."
      return 0
    else
      log "Existing file is only ${existing_size} bytes (truncated) — re-downloading."
      rm -f "${CSV_PATH}"
    fi
  fi
  log "Downloading Price Paid Data — complete history (5GB+, will take a few minutes)..."
  if ! curl -fSL --retry 3 --retry-delay 2 --connect-timeout 15 -o "${CSV_PATH}" "${PRIMARY_URL}"; then
    log "Primary URL failed — retrying via fallback URL..."
    rm -f "${CSV_PATH}"
    curl -fSL --retry 3 --retry-delay 2 --connect-timeout 15 -o "${CSV_PATH}" "${FALLBACK_URL}" \
      || fail "Both download URLs failed. Grab it manually from https://www.gov.uk/government/statistical-data-sets/price-paid-data-downloads and place at ${CSV_PATH}"
  fi
  local size
  size=$(stat -c%s "${CSV_PATH}" 2>/dev/null || stat -f%z "${CSV_PATH}")
  [ "${size}" -ge "${MIN_BYTES}" ] || fail "Downloaded file only ${size} bytes — likely truncated/error page."
  local row_count
  row_count=$(wc -l < "${CSV_PATH}")
  log "Downloaded OK: ${size} bytes, ${row_count} rows (floor: ${MIN_EXPECTED_ROWS})."
  if [ "${row_count}" -lt "${MIN_EXPECTED_ROWS}" ]; then
    fail "Row count (${row_count}) below floor of ${MIN_EXPECTED_ROWS}. Delete ${CSV_PATH} and re-run."
  fi
}

verify_loaded_count() {
  local engine="$1" actual="$2"
  if [ "${actual}" -lt "${MIN_EXPECTED_ROWS}" ]; then
    fail "${engine} loaded only ${actual} rows (expected at least ${MIN_EXPECTED_ROWS}). Check: docker logs <container>."
  fi
  log "${engine}: ${actual} rows confirmed. OK."
}

download_dataset

log "Creating schema + loading PostgreSQL 17 (this will take a while for 20M+ rows)..."
docker exec -i postgres17 psql 'postgresql://postgres:SecurePassword123!@127.0.0.1:5432/postgres' < ./sql/postgres_schema.sql
docker exec -i postgres17 psql 'postgresql://postgres:SecurePassword123!@127.0.0.1:5432/postgres' \
  -c "COPY uk_property_prices FROM '/data/${CSV_FILENAME}' WITH (FORMAT csv, HEADER false, NULL '');"

log "Creating schema + loading CedarDB..."
docker run --rm -i --net=host postgres:alpine psql 'postgresql://postgres:SecurePassword123!@127.0.0.1:5433/postgres' < ./sql/postgres_schema.sql
docker run --rm --net=host postgres:alpine psql 'postgresql://postgres:SecurePassword123!@127.0.0.1:5433/postgres' \
  -c "COPY uk_property_prices FROM '/data/${CSV_FILENAME}' WITH (FORMAT csv, HEADER false, NULL '');"

log "Creating schema + loading ClickHouse..."
docker exec -i clickhouse_server clickhouse-client < ./sql/clickhouse_schema.sql
docker exec -i clickhouse_server bash -c \
  "clickhouse-client --date_time_input_format=best_effort --query='INSERT INTO uk_property_prices FORMAT CSV' < /data/${CSV_FILENAME}"

log "Creating schema + loading CrateDB..."
sudo sysctl -w vm.max_map_count=262144 || log "WARNING: could not set vm.max_map_count."
docker exec -i cratedb crash < ./sql/cratedb_schema.sql
docker exec -i cratedb crash -c "
COPY uk_property_prices
FROM 'file:///host_data/${CSV_FILENAME}'
WITH (format = 'csv', header = false, empty_string_as_null = true);
" || fail "CrateDB's local-file COPY failed. Check ./data is mounted at /host_data in docker-compose.yml."

log "Verifying row counts against floor of ${MIN_EXPECTED_ROWS}..."
pg_count=$(docker exec -i postgres17 psql 'postgresql://postgres:SecurePassword123!@127.0.0.1:5432/postgres' -tAc "SELECT count(*) FROM uk_property_prices;" | tr -d '[:space:]')
verify_loaded_count "PostgreSQL" "${pg_count}"
cedar_count=$(docker run --rm --net=host postgres:alpine psql 'postgresql://postgres:SecurePassword123!@127.0.0.1:5433/postgres' -tAc "SELECT count(*) FROM uk_property_prices;" | tr -d '[:space:]')
verify_loaded_count "CedarDB" "${cedar_count}"
ch_count=$(docker exec -i clickhouse_server clickhouse-client -q "SELECT count() FROM uk_property_prices" | tr -d '[:space:]')
verify_loaded_count "ClickHouse" "${ch_count}"
crate_count=$(docker exec -i cratedb crash -c "SELECT count(*) FROM uk_property_prices;" --format=csv | grep -E '^[0-9]+$' | head -1)
verify_loaded_count "CrateDB" "${crate_count}"

log "All four engines loaded and verified (floor: ${MIN_EXPECTED_ROWS} rows). Safe to benchmark."
log "Note: exact row counts may differ slightly between engines and future runs — the file grows monthly."
