# Heap to PAX — Reproducible Storage Engine Benchmark

Companion repo to ["From Heap to Columnar to Lucene to PAX"](#) — a hands-on comparison
of how PostgreSQL, ClickHouse, CrateDB, and CedarDB physically store and access data.

This isn't a theory post. Every number in the blog comes from these exact containers,
running on the same host, against the same public dataset. Clone it, run it, and check
the numbers yourself — or run it on your own hardware and open a PR with your results.

## What's in here

```
heap-to-pax-benchmark/
├── docker-compose.yml     # PostgreSQL 17, ClickHouse, CrateDB, CedarDB — one stack
├── sql/                   # Schema per engine
│   ├── postgres_schema.sql   (also used for CedarDB — Postgres wire protocol compatible)
│   ├── clickhouse_schema.sql
│   └── cratedb_schema.sql
├── scripts/
│   ├── load_data.sh       # Downloads the dataset and loads all four engines
│   └── benchmark.sh       # Runs the same 3 queries against all four, times each
└── results/
    └── RESULTS.md         # Captured runs — hardware, versions, timings
```

## Dataset

[UK HM Land Registry "Price Paid Data" — 2023](https://www.gov.uk/government/collections/price-paid-data).
Public, real, and reproducible: **860,931 property transaction records**, 16 columns
(price, transaction date, address fields, tenure, property type, new-build flag).
Released under the Open Government Licence.

## Requirements

- Docker + Docker Compose
- `psql` client (or use the `postgres:alpine` throwaway container as shown in the scripts)
- ~4 GB free RAM per engine recommended; tested on an AWS `r6a.xlarge` (4 vCPU / 32 GiB / NVMe)
- For CrateDB: `sudo sysctl -w vm.max_map_count=262144` on the host before starting

## Running it

```bash
git clone <this-repo>
cd heap-to-pax-benchmark

# 1. Start all four engines
docker compose up -d

# 2. Load the dataset into all four
./scripts/load_data.sh

# 3. Run the benchmark suite
./scripts/benchmark.sh | tee results/run_$(date +%Y%m%d_%H%M%S).md
```

## The three benchmark queries

| # | Query | What it's testing |
|---|-------|--------------------|
| 1 | `street` matches `"HIGH ROAD"` AND `price > 500000` | Search / text-match access path |
| 2 | `GROUP BY town_city` (count + avg price) | Analytical aggregation / scan |
| 3 | `UPDATE` one row by primary key, then point-lookup | Transactional mutation + read-back |

All three are run against all four engines using each engine's native SQL dialect for
that operation (e.g., CrateDB's `MATCH()` vs. Postgres's `ILIKE` vs. ClickHouse's
`positionCaseInsensitive()`), because forcing identical SQL across engines with very
different query languages would be a less honest test than using each engine's intended
idiom for the same task.

## Honesty notes / caveats

- **Shared hardware, not isolated instances.** All four engines run as Docker containers
  on one 4-vCPU host. This is an *architecture* comparison, not an isolated-hardware
  performance benchmark — don't read the timings as "engine X is N times faster than Y"
  in a vacuum.
- **Timing method.** `benchmark.sh` wraps every query in bash's own wall-clock timer so
  all four are measured the same way, rather than trusting each engine's self-reported
  timing (which differ in what they include/exclude).
- **ClickHouse UPDATE is asynchronous.** `ALTER TABLE ... UPDATE` returns as soon as the
  mutation is *queued*, not once it's applied. The timing for that step measures
  acceptance latency, not completion — called out explicitly in the results.
- **860k rows is a moderate dataset**, deliberately chosen to be big enough to show real
  differences but small enough that anyone can download and run this on a laptop.
  ClickHouse's advantage widens further at billion-row scale — this repo doesn't claim
  to show that.

## Contributing your own run

Ran this on different hardware or a bigger dataset? Open a PR adding your run to
`results/RESULTS.md` with your host spec included. More data points make the comparison
more useful to everyone, not less credible for the original author.

## License

MIT for the code in this repo. Dataset is UK Crown copyright under the Open Government
Licence v3.0.

## Optional: testing "PostgreSQL is index-rich, this isn't a fair test"

Our search query only ran against Postgres's primary key B-tree by default -- which
can't help a leading-wildcard `ILIKE` pattern at all. If you want to test PostgreSQL's
actual answer to fast substring search (`pg_trgm`, a trigram-based GIN index) yourself
rather than take our word for the result:

```bash
./scripts/add_pg_trgm_index.sh
```

This adds the index, confirms via `EXPLAIN ANALYZE` that the planner actually uses it,
and re-runs the timed search query. Building it over 31M+ rows takes a few minutes --
worth reporting as part of the cost, not just the query speedup (or lack of one). See
`results/FIELD_NOTES.md` for our own result and why it went against the obvious
prediction.

## Tearing down

```bash
./scripts/teardown.sh                # stops containers, removes volumes, keeps the dataset
./scripts/teardown.sh --purge-data   # also deletes the downloaded CSV (next load re-downloads ~5GB)
```
