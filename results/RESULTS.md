# Captured Benchmark Results

## Run 1 — author's original run

**Host:** AWS EC2 `r6a.xlarge` — 4 vCPU, 32 GiB RAM, 3 TB NVMe (Ubuntu), all four engines
as Docker containers on the same host (shared 4 vCPUs — not isolated hardware).

**Versions:** PostgreSQL 17 (`postgres:17-alpine`) · ClickHouse (`latest`) ·
CrateDB 6.4.2 (`latest`) · CedarDB (`latest`)

**Dataset:** UK Land Registry Price Paid Data — complete history since 1995
(`pp-complete.csv`), **31,430,611 rows**, confirmed identical across all four engines.
File size 5,494,145,759 bytes (~5.1 GiB). Dataset grows monthly; exact count will differ
on future runs.

**Configuration notes (un-tuned, as-shipped defaults):**
- CrateDB: default `number_of_shards` (4, minimum for single-node) and default
  `refresh_interval` (1000ms) — neither was overridden for bulk load.
- ClickHouse: `MergeTree` ordered by `(town_city, date_transacted)`.
- All timings measured with bash's own wall-clock timer (`time`), not each engine's
  self-reported timing, for a consistent measurement method across all four.

### Query 1 — Search (`street` matches "HIGH ROAD" AND `price > 500000`)

| Engine | Wall time |
|---|---|
| PostgreSQL (no secondary index) | 0.465 sec |
| PostgreSQL (with `pg_trgm` GIN index on `street`) | 0.543 sec |
| CedarDB | 0.489 sec |
| ClickHouse | **0.166 sec** |
| CrateDB | 0.366 sec |

**On the PostgreSQL indexing follow-up:** added `pg_trgm` + a GIN trigram index on
`street` specifically to test the "PostgreSQL has rich indexing" objection rather than
just assert it. Confirmed via `EXPLAIN ANALYZE` that the planner used the index
(`Bitmap Index Scan`), not a sequential scan. Result: the index made this *specific*
query marginally slower, not faster — because `"HIGH ROAD"` is a common substring and
the query has `LIMIT 10` with no `ORDER BY`, so an unindexed scan can stop as soon as
it finds 10 matches, while the index still has to build a bitmap over ~36k candidate
rows and fetch/recheck the matching heap blocks. Full explanation and `EXPLAIN
ANALYZE` output in `FIELD_NOTES.md`. Takeaway: PostgreSQL's indexing is real and
powerful, but "add an index" isn't automatically a win — it depends on selectivity and
query shape, and this is exactly the kind of case where that nuance matters.

### Query 2 — Aggregation (`GROUP BY town_city`, count + avg price)

| Engine | Wall time |
|---|---|
| PostgreSQL | 7.758 sec |
| CedarDB | 1.070 sec |
| ClickHouse | **0.450 sec** |
| CrateDB | 4.548 sec |

### Query 3 — Point mutation (`UPDATE` by PK, then point-lookup read-back)

| Engine | Wall time | Notes |
|---|---|---|
| PostgreSQL | **0.071 sec** | Synchronous, in-place-ish MVCC update, single row. |
| CedarDB | 0.327 sec | |
| ClickHouse | 0.339 sec | Async mutation — this measures how fast `ALTER TABLE ... UPDATE` is *accepted*, not when it's fully applied in the background. Not a like-for-like number against the other three. |
| CrateDB | 0.571 sec | Includes explicit `REFRESH TABLE` (Lucene segment refresh) before the point-lookup would see the update — without it, the read-back could return stale data. |

## Reading these numbers honestly

**ClickHouse won every read query**, and by a wide margin on aggregation (17x
faster than PostgreSQL for the same `GROUP BY`) — consistent with its columnar,
part-based architecture and no per-row index maintenance getting in the way of scans.

**PostgreSQL won the point mutation** — its heap + MVCC design is built exactly for
this: find one row, change it, done, with the durability guarantee already baked into
every write. This is the one query type where the "heap" philosophy is a genuine
advantage, not a liability.

**CrateDB's aggregation number (4.548 sec) sits much closer to PostgreSQL's than to
ClickHouse's**, despite Lucene's Doc Values being architecturally similar in spirit to
a columnar structure. Before attributing this to "Lucene is just slower," remember this
ran with CrateDB's default 4-shard fan-out and default 1000ms refresh interval — both
things CrateDB's own documentation recommends tuning for bulk workloads
(https://cratedb.com/docs/guide/performance/inserts/bulk.html,
https://cratedb.com/docs/crate/reference/en/latest/general/ddl/sharding.html). This
result describes CrateDB out-of-the-box, not CrateDB tuned for this workload.

**Load time observations (see `FIELD_NOTES.md` for full detail, not repeated here as
exact numbers since we didn't capture precise per-engine load timings — only
completion order):** CedarDB visibly loaded faster than PostgreSQL for the same 31.4M
rows, and ClickHouse's `INSERT` returned almost instantly — but "returned quickly"
undercounts real cost for both: CedarDB's cold/columnar migration and ClickHouse's
background part merges happen asynchronously and weren't measured here. Treat "which
one finished loading first" as directionally interesting, not as a load-performance
benchmark result.

---

## Add your own run

Copy the tables above, fill in your host spec, versions, and numbers, and open a PR.
Multiple runs across different hardware make this a more useful reference for readers
than a single benchmark ever could.

| Query | PostgreSQL | ClickHouse | CrateDB | CedarDB |
|---|---|---|---|---|
| 1. Search | | | | |
| 2. Aggregation | | | | |
| 3. Point mutation | | | | |
