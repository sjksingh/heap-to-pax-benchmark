-- Optional: adds a trigram GIN index on `street`, PostgreSQL's actual answer
-- to fast substring/fuzzy text search (what CrateDB's Lucene FULLTEXT index
-- and ClickHouse's columnar layout are doing for the same search query).
--
-- Spoiler from our run: it did NOT make the benchmark search query faster --
-- see results/FIELD_NOTES.md for the full EXPLAIN ANALYZE breakdown and why.
-- Building this index over 31M+ rows took ~3 minutes on our r6a.xlarge host.

CREATE EXTENSION IF NOT EXISTS pg_trgm;
CREATE INDEX IF NOT EXISTS idx_street_trgm ON uk_property_prices USING GIN (street gin_trgm_ops);
ANALYZE uk_property_prices;
