#!/usr/bin/env bash
# Runs the same 3 queries against all four engines and times each with
# bash's own wall-clock timer (not each engine's self-reported timing),
# so every number in the results table is measured the same way.
#
# Queries:
#   1. Search      — street matches "HIGH ROAD" AND price > 500,000
#   2. Aggregation — GROUP BY town_city (count + avg price)
#   3. Mutation    — UPDATE one row by PK, then point-lookup read-back
#
# Usage: ./scripts/benchmark.sh | tee results/run_$(date +%Y%m%d_%H%M%S).md

set -euo pipefail
TIMEFORMAT='%R'   # bash `time` prints only wall-clock seconds
TXN_ID='{F5E8B081-422E-3A13-E053-6C04A8C060B7}'

pg_query()      { docker exec -i postgres17 psql 'postgresql://postgres:SecurePassword123!@127.0.0.1:5432/postgres' -c "$1" > /tmp/out.log 2>&1; }
cedar_query()   { docker run --rm --net=host postgres:alpine psql 'postgresql://postgres:SecurePassword123!@127.0.0.1:5433/postgres' -c "$1" > /tmp/out.log 2>&1; }
ch_query()      { docker exec -i clickhouse_server clickhouse-client --query="$1" > /tmp/out.log 2>&1; }
crate_query()   { docker exec -i cratedb crash -c "$1" > /tmp/out.log 2>&1; }

time_it() {
  local label="$1"; shift
  local t
  t=$( { time "$@" ; } 2>&1 )
  printf "| %-12s | %8s sec |\n" "$label" "$t"
}

echo "# Benchmark run — $(date -u +%Y-%m-%dT%H:%M:%SZ)"
echo
echo "Host: r6a.xlarge (4 vCPU / 32 GiB), all engines as Docker containers on the same box."
echo "Dataset: UK Land Registry Price Paid Data — complete history since 1995 (31,430,611 rows at time of this run; grows monthly)."
echo

echo "## 1. Search — street ILIKE/MATCH '%HIGH ROAD%' AND price > 500000"
echo '```'
echo "| engine       | wall time  |"
echo "|--------------|------------|"
time_it "PostgreSQL" pg_query "SELECT price, date_transacted, street, town_city FROM uk_property_prices WHERE street ILIKE '%HIGH ROAD%' AND price > 500000 LIMIT 10;"
time_it "CedarDB"    cedar_query "SELECT price, date_transacted, street, town_city FROM uk_property_prices WHERE street ILIKE '%HIGH ROAD%' AND price > 500000 LIMIT 10;"
time_it "ClickHouse" ch_query "SELECT price, date_transacted, street, town_city FROM uk_property_prices WHERE positionCaseInsensitive(street, 'HIGH ROAD') > 0 AND price > 500000 LIMIT 10"
time_it "CrateDB"    crate_query "SELECT price, date_transacted, street, town_city FROM uk_property_prices WHERE MATCH(street, 'HIGH ROAD') AND price > 500000 LIMIT 10;"
echo '```'
echo

echo "## 2. Aggregation — GROUP BY town_city (count + avg price)"
echo '```'
echo "| engine       | wall time  |"
echo "|--------------|------------|"
time_it "PostgreSQL" pg_query "SELECT town_city, COUNT(*), AVG(price)::int FROM uk_property_prices GROUP BY town_city ORDER BY 2 DESC LIMIT 10;"
time_it "CedarDB"    cedar_query "SELECT town_city, COUNT(*), AVG(price)::int FROM uk_property_prices GROUP BY town_city ORDER BY 2 DESC LIMIT 10;"
time_it "ClickHouse" ch_query "SELECT town_city, count() as sales_count, round(avg(price)) FROM uk_property_prices GROUP BY town_city ORDER BY sales_count DESC LIMIT 10"
time_it "CrateDB"    crate_query "SELECT town_city, COUNT(*) as sales_count, AVG(price)::int FROM uk_property_prices GROUP BY town_city ORDER BY sales_count DESC LIMIT 10;"
echo '```'
echo

echo "## 3. Point mutation — UPDATE by PK + point-lookup read-back"
echo '```'
echo "| engine       | wall time  |"
echo "|--------------|------------|"
time_it "PostgreSQL" pg_query "UPDATE uk_property_prices SET price = 9999999 WHERE transaction_id = '${TXN_ID}'; SELECT transaction_id, price FROM uk_property_prices WHERE transaction_id = '${TXN_ID}';"
time_it "CedarDB"    cedar_query "UPDATE uk_property_prices SET price = 9999999 WHERE transaction_id = '${TXN_ID}'; SELECT transaction_id, price FROM uk_property_prices WHERE transaction_id = '${TXN_ID}';"
time_it "ClickHouse" ch_query "ALTER TABLE uk_property_prices UPDATE price = 9999999 WHERE transaction_id = '${TXN_ID}'"
time_it "CrateDB"    crate_query "UPDATE uk_property_prices SET price = 9999999 WHERE transaction_id = '${TXN_ID}'; REFRESH TABLE uk_property_prices; SELECT transaction_id, price FROM uk_property_prices WHERE transaction_id = '${TXN_ID}';"
echo '```'
echo
echo "> Note: ClickHouse's UPDATE is an async mutation (ALTER TABLE ... UPDATE)."
echo "> The wall time above measures how long the ALTER statement takes to be *accepted*,"
echo "> not how long until the mutation is fully applied in the background — call that out"
echo "> explicitly in the post so it's not read as an apples-to-apples number."
