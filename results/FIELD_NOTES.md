# Field Notes — captured during the live benchmark run

These are the real-time observations and explanations that came up while actually
running the load against 31,430,611 rows. This is the "why," not just the "what" —
meant to be folded into the blog body, not left as a chat transcript.

---

## Why PostgreSQL's COPY is slow for a 31M-row bulk load

**Observation:** PostgreSQL took noticeably longer to load ~31.4M rows than
ClickHouse or CrateDB did for the same file, even using `COPY` — the tool
specifically designed for bulk loading.

**Why, mechanically:**

1. **WAL is not bypassed by default.** Every row inserted via `COPY` still
   generates a WAL record before its heap page is considered durable.
   PostgreSQL's crash-safety guarantee applies uniformly — there's no
   "bulk mode" that silently waives write-ahead logging. Unless you explicitly
   use `UNLOGGED` tables, disable `synchronous_commit`, or turn off `fsync`
   (none of which we did — this run represents a realistic default OLTP
   config, not a hand-tuned one), you pay full WAL overhead per row.

2. **Index maintenance happens inline, per row.** `COPY` does not defer
   B-tree maintenance to the end of the load. Every row insert touches the
   primary key's B-tree immediately. With 31M rows and one index, that's
   31M heap writes *and* 31M index page touches, interleaved.

3. **It's a single writer, single WAL stream.** One `COPY` invocation is one
   backend process doing sequential inserts — no intra-statement
   parallelism. (You *can* get parallelism by splitting the file and running
   multiple concurrent `COPY` sessions, but that wasn't what we did here, and
   it doesn't change the per-row WAL/index cost, just spreads it across
   connections.)

**The contrast that makes the post's point concrete:** ClickHouse and CrateDB
don't pay this same per-row cost on load. They batch into immutable structures
(MergeTree parts, Lucene segments) and build their indexing structures
(sparse index, Doc Values, BKD trees) in bulk after ingest, often with looser
durability guarantees on that specific batch than PostgreSQL's per-row WAL
commit. That's the heap's philosophy showing its actual cost: PostgreSQL is
built to never lose a committed row, not to load 31 million rows as fast as
mechanically possible. ClickHouse/CrateDB made a different bet, and the load
time difference we watched happen live is the receipt for that bet.

---

## What is `pg_bulkload`? (came up mid-conversation, worth explaining in the post)

`pg_bulkload` is a third-party PostgreSQL extension/tool (not built into core
Postgres) designed specifically to load data faster than standard `COPY` by
taking a **direct-path load** approach — conceptually similar to Oracle
SQL*Loader's direct-path mode.

What it actually does differently from `COPY`:

- **Writes heap pages directly**, bypassing the normal buffer manager /
  shared_buffers path that regular `COPY` and `INSERT` go through.
- **Defers or minimizes WAL writes** during the load (depending on
  configuration — e.g., loading into a table created in the same transaction,
  which PostgreSQL can already optimize this way even with plain `COPY`).
- **Builds/refreshes indexes in bulk after the load**, rather than
  maintaining them row-by-row during ingest — much closer to how
  ClickHouse/CrateDB behave.
- Runs largely **outside normal transactional semantics** for the load
  itself — which is exactly the trade-off: you get speed by giving up some
  of the crash-safety and isolation guarantees a normal `COPY` still respects.

**Why we didn't use it here:** the whole point of this benchmark is to compare
each engine's *default, realistic* behavior — not the fastest possible
loading trick for any one of them. Using `pg_bulkload` would make PostgreSQL's
number better, but it would stop being a fair comparison of "what you get out
of the box," which is the actual subject of the post. Worth a callout as a
caveat/footnote rather than baking it into the main benchmark: readers who
need fast bulk loads in Postgres specifically should know this tool exists.

---

## Ingestion path per engine (ASCII, for the blog)

Same shape as the storage-architecture diagrams in the post — but this time
tracing what actually happens to a row from `COPY`/`INSERT` down to disk
during bulk load, since that's the step we watched run live.

### PostgreSQL — per-row, WAL-first, index-inline

```
COPY uk_property_prices FROM ...
        │
        ▼
   Backend Process (single writer, this session)
        │
        ├──► WAL record written & fsynced   ◄── durability paid HERE, per row
        │         │
        │         ▼
        ├──► Heap page written in shared_buffers
        │         │
        │         ▼
        └──► B-Tree index (transaction_id PK) updated inline
                  │
                  ▼
        (later, async) Checkpoint flushes dirty
        shared_buffer pages to heap files on disk
```
Every row pays WAL + index cost before the row is "done." Nothing is deferred.

### CedarDB — per-row into hot row store, columnar cold storage deferred

```
COPY uk_property_prices FROM ...
        │
        ▼
   Colibri storage engine
        │
        ▼
   Hot / Mutable row store   ◄── new rows land here first, row-oriented
        │
        │  (background, not during this load)
        ▼
   Cold / Analytical columnar store (PAX)
        ◄── compaction/migration happens later, not part of ingest latency
```
Ingest still goes through a row-oriented, transactional path — this is why
CedarDB's load behavior looks more like Postgres than like ClickHouse. The
columnar/PAX side of Colibri is a downstream concern, not an ingest-time one.

### ClickHouse — batched, part-based, index built after the fact

```
INSERT INTO uk_property_prices FORMAT CSV
        │
        ▼
   Immutable Part created (this INSERT = one part)
        │
        ├──► Column files written (timestamp, price, town_city, ...)
        ├──► Primary (sparse) index built for this part
        │
        ▼
   (background, async) Merges combine this part
   with others into larger parts over time
```
No per-row WAL. No per-row index maintenance — the sparse index is built once
per part, not touched per row. This is the structural reason bulk load is
fast: durability and indexing are part-level operations, not row-level ones.

### CrateDB — per-shard Lucene segment writes, async refresh

```
COPY uk_property_prices FROM 'file:///host_data/...'
        │
        ▼
   Distributed across shards (single node here → still shard-partitioned)
        │
        ▼
   Lucene segment written per shard (new, immutable segment)
        │
        ├──► Inverted index (street FULLTEXT) built for this segment
        ├──► Doc Values (columnar) built for this segment
        │
        ▼
   (async, default ~1000ms) REFRESH makes new segment visible to queries
        │
        ▼
   (background) Segment merges combine smaller segments over time
```
Like ClickHouse, indexing happens at segment granularity, not per row — but
CrateDB still shards even a single-node load, which is part of why its
write path looks structurally different from Postgres's despite both being
"transactional-ish."

---

## Observation: CedarDB loaded faster than PostgreSQL for the same 31.4M rows

Both completed `COPY 31430611` — same row count, same file, same host. CedarDB
finished noticeably faster than PostgreSQL. Worth reporting in the post, but
**we did not capture exact wall-clock timings for this step** (only order of
completion) — if this goes in the blog, it needs a real number, not a
vibe. Re-run with `time` wrapped around each `COPY` step specifically (not
just the aggregate benchmark queries) before publishing this claim.

Plausible explanations, none yet confirmed — flag as "worth investigating,"
not settled fact:

1. **Compiled query execution.** CedarDB's HyPer/Umbra lineage compiles
   queries (including, plausibly, the COPY/bulk-load path) rather than using
   an interpreted executor the way Postgres's COPY parsing/tuple formation
   works. Compiled code can process rows with less per-row interpretation
   overhead.
2. **Different durability defaults.** If CedarDB's default durability/WAL
   behavior during bulk load is less strict than Postgres's default
   `synchronous_commit = on`, that would produce a speed advantage that isn't
   really an architecture win — it's a trade against crash-safety. This needs
   checking against CedarDB's actual docs before claiming it as a strength in
   the post. A speed win "because it fsyncs less" is a very different claim
   than a speed win "because compiled execution is more efficient," and
   conflating them would be exactly the kind of noise this post is trying to
   avoid.

Action item before publishing: confirm CedarDB's default durability
guarantees for `COPY`, and get an actual timed number for both engines'
load step, not just "which one printed done first."

## "Fast is just an illusion" — ClickHouse's INSERT completion isn't the whole cost

Sharp catch mid-run, worth quoting close to verbatim in the post: ClickHouse's
`INSERT` returning quickly only means the immutable part was written — it
does **not** mean the data reached its steady-state, queryable-efficiently
form. Background merges (combining that new part with existing parts into
larger ones) happen asynchronously, on ClickHouse's own schedule, and we have
no visibility into how many merge cycles ran, how long they took, or whether
they'd even finished by the time we moved on to benchmarking.

This matters methodologically: if we only measure "time until `INSERT`
returns," we're measuring the cheapest part of ClickHouse's total ingest
cost, not the whole thing. A fairer comparison would also check
`system.parts` / `system.merges` for outstanding background work before
running the aggregation benchmark against it — otherwise we might be
benchmarking ClickHouse mid-merge (extra part-scanning overhead) or
post-merge (steady state), and not know which, run to run.

**Same logic applies to CrateDB's async REFRESH** (already noted above) and
arguably to Postgres's checkpoint/WAL flush timing too — every engine here
defers *some* cost to the background. The honest framing for the post isn't
"ClickHouse is fastest," it's: **each engine moves the cost of durability and
structure-building to a different point in time, and "how fast did the
command return" only measures where each engine chose to put that cost, not
whether the total cost is actually lower.**

Action item before publishing: check `system.parts`/`system.merges` on
ClickHouse after load completes, before running the benchmark queries, and
note whether merges were still in flight.

## CrateDB ingest slowness — verified against official docs, not just inference

Claims below were checked against CrateDB's own documentation before being
trusted for the post — flagging this explicitly since the whole point of
this exercise is not publishing unverified guesses.

1. **`refresh_interval` default is 1000ms.** New rows land in a memory buffer
   + translog first, and only become in-memory Lucene segments once the
   periodic refresh fires. CrateDB's own official performance guide
   recommends explicitly setting `refresh_interval = 0` before a bulk
   `COPY FROM` and restoring it afterward — CrateDB's own engineers consider
   this overhead significant enough to document a workaround for it.
   Source: https://cratedb.com/docs/guide/performance/inserts/bulk.html

2. **Default `number_of_shards` is a minimum of 4**, even on a single-node
   cluster, if not explicitly set at table creation — with default
   replica settings effectively doubling that. Our schema did not set
   `number_of_shards`, so this run used CrateDB's default shard fan-out.
   Source: https://cratedb.com/docs/crate/reference/en/latest/general/ddl/sharding.html

**Important framing for the post:** this test ran CrateDB completely
un-tuned — no `refresh_interval=0`, no `number_of_shards` override. That's
the honest "what a reader gets by cloning this repo and running it as-is"
number. But if CrateDB's load time lands close to PostgreSQL's, the fair
sentence in the post is "CrateDB un-tuned for bulk load looks like this,"
not "CrateDB is inherently this slow" — those are different claims, and only
the first one is something we actually tested.

## Anticipated pushback: "PostgreSQL has rich indexing, this isn't a fair test"

Fair criticism, and we tested it rather than just arguing about it.

**The gap:** our search query (`street ILIKE '%HIGH ROAD%'`, leading wildcard) ran
against PostgreSQL with only its primary key B-tree — no secondary index that could
actually help this access pattern. Meanwhile CrateDB got a purpose-built Lucene
`FULLTEXT` index and ClickHouse got its columnar layout. That's not a fair comparison
of what each engine can do at its best.

**What we did about it:** added the `pg_trgm` extension and built a GIN trigram index
on `street` — PostgreSQL's actual answer to fast substring/fuzzy text search. Index
build over 31.4M rows took ~3 minutes (08:12–08:15 PT). Confirmed via `EXPLAIN ANALYZE`
that the planner used it (`Bitmap Index Scan on idx_street_trgm`), not a sequential scan.

**Result: the index didn't help for this query.**

| | Wall time |
|---|---|
| PostgreSQL, no secondary index | 0.465 sec |
| PostgreSQL, with `pg_trgm` GIN index | 0.543 sec |

Slightly *slower* with the index, not faster. Why: `"HIGH ROAD"` is a common
substring (36,044 rows matched the index condition before filtering), and our query
has `LIMIT 10` with no `ORDER BY`. An unindexed sequential scan can stop as soon as it
finds 10 matches — since matches are common and spread throughout the table, it likely
found 10 early without scanning anywhere near all 31.4M rows. The trigram index, by
contrast, still has to build a bitmap from ~36k candidate rows, fetch the relevant heap
blocks (2,684 of them), and recheck/filter down to 10 — real work that a lucky early-exit
sequential scan simply skips.

**The honest, non-defensive conclusion for the post:** PostgreSQL's indexing
ecosystem (`pg_trgm`, GIN, GiST, BRIN, full-text search, JSONB, etc.) is real and
powerful — but "add an index" is not automatically a win. It depends on selectivity.
For a *rare* street name, the trigram index would very likely win decisively. For a
common one, with a small `LIMIT` and no ordering, an unindexed scan can beat it. This
is a better, more defensible answer to "PG is index-rich" than either ignoring the
critique or declaring the index a clean victory — because the real answer is "it
depends," and we have the numbers to show why.

**Methodological note:** the `EXPLAIN ANALYZE` run (1737ms) and the timed re-run
(543ms) differ mainly because of cache warming — the first touch of those heap/index
pages pulled them from disk; the second found them already cached. Not a contradiction,
but worth being explicit about so the two numbers don't look inconsistent.

## Attribution

Both of us are accountable for what ends up in the post — this file exists so
none of the reasoning developed live during the actual run gets lost or
paraphrased incorrectly later. Pull from here directly when writing the
"why" sections of the blog rather than reconstructing from memory.
