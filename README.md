# Heap to PAX — Reproducible Storage Engine Benchmark

Companion repo to ["From Heap to Columnar to Lucene to PAX"](#) — a hands-on comparison
of how PostgreSQL, ClickHouse, CrateDB, and CedarDB physically store and access data.

This isn't a theory post. Every number in the blog comes from these exact containers,
running on the same host, against the same public dataset. Clone it, run it, and check
the numbers yourself — or run it on your own hardware and open a PR with your results.

## What's in here

```
heap-to-pax-benchmark/
├── docker-compose.yml # PostgreSQL 17, ClickHouse, CrateDB, CedarDB — one stack
├── sql/ # Schema per engine
│ ├── postgres_schema.sql (also used for CedarDB — Postgres wire protocol compatible)
│ ├── clickhouse_schema.sql
│ └── cratedb_schema.sql
├── scripts/
│ ├── load_data.sh # Downloads the dataset and loads all four engines
│ └── benchmark.sh # Runs the same 3 queries against all four, times each
└── results/
└── RESULTS.md # Captured runs — hardware, versions, timings
```


## Dataset

[UK HM Land Registry "Price Paid Data" — complete history since 1995](https://www.gov.uk/government/statistical-data-sets/price-paid-data-downloads)
(`pp-complete.csv`). Public, real, and reproducible: **20M+ property transaction
records** (it grows monthly — exact count depends on when you run this), 16 columns
(price, transaction date, address fields, tenure, property type, new-build flag).
File is 5GB+. Released under the Open Government Licence.

Because the row count grows every month, `load_data.sh` validates against a floor
(20M rows) rather than an exact target — don't be surprised if your count is higher
than what's in `RESULTS.md`.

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
- **31.4M rows is a real-world-scale dataset**, big enough to show meaningful
  architectural differences while still being downloadable and runnable on a single
  EC2 instance. ClickHouse's advantage widens further at billion-row scale — this repo
  doesn't claim to show that.
- **CrateDB was tested single-node.** A 4-shard fan-out on one machine is not the same
  as a distributed cluster — this benchmark doesn't test CrateDB's distributed query
  or replication behavior.
- **CedarDB's HTAP claim was not tested here.** We did not run concurrent OLTP writes
  and OLAP reads against it — only sequential load-then-query, same as the other three.

## Troubleshooting

- **Download fails / hangs / stops silently.** The Land Registry's S3-website endpoint
  does an internal redirect and the target hostname has changed before (`prod` →
  `prod1`, previously `prod2`). `load_data.sh` now tries a primary URL, falls back to a
  second, and verifies both the byte size and row count before trusting the file —
  if both fail, it will tell you explicitly and point you to the official download page
  (https://www.gov.uk/government/statistical-data-sets/price-paid-data-downloads) to
  grab the file by hand and drop it at `data/pp-complete.csv`.
- **CrateDB's `COPY FROM` fails.** CrateDB reads the same locally-downloaded file as
  the other three engines, mounted read-only at `/host_data` inside its container
  (kept separate from CrateDB's own internal `/data` volume). If this fails, confirm
  `./data:/host_data:ro` is present under the `cratedb` service in `docker-compose.yml`
  and that `pp-complete.csv` actually exists in `./data` on the host.
- **Row counts don't match after loading.** `load_data.sh` checks this automatically
  per engine and will fail loudly rather than let you benchmark against a partially
  loaded table. If you see a failure here, check `docker logs <container>` for that
  engine before re-running.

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

## Contributing your own run

Ran this on different hardware or a bigger dataset? Open a PR adding your run to
`results/RESULTS.md` with your host spec included. More data points make the comparison
more useful to everyone, not less credible for the original author.

## License

MIT for the code in this repo. Dataset is UK Crown copyright under the Open Government
Licence v3.0.
