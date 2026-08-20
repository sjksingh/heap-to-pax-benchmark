#!/usr/bin/env bash
set -euo pipefail

echo "==> Adding pg_trgm extension + GIN trigram index on street (this can take a few minutes over 30M+ rows)..."
time docker exec -i postgres17 psql 'postgresql://postgres:SecurePassword123!@127.0.0.1:5432/postgres' < ./sql/postgres_pg_trgm_index.sql

echo "==> Confirming the planner actually uses it (should show Bitmap Index Scan on idx_street_trgm, not Seq Scan):"
docker exec -i postgres17 psql 'postgresql://postgres:SecurePassword123!@127.0.0.1:5432/postgres' -c "
EXPLAIN ANALYZE SELECT price, date_transacted, street, town_city FROM uk_property_prices WHERE street ILIKE '%HIGH ROAD%' AND price > 500000 LIMIT 10;
"

echo "==> Re-running the timed search query with the index in place:"
time docker exec -i postgres17 psql 'postgresql://postgres:SecurePassword123!@127.0.0.1:5432/postgres' -c "SELECT price, date_transacted, street, town_city FROM uk_property_prices WHERE street ILIKE '%HIGH ROAD%' AND price > 500000 LIMIT 10;"
