# Performance Report

All numbers were measured on the local demo database (105,254 tickets, 323,324 seats, 67,275 bookings; 155 MB),
PostgreSQL 18.6 with `shared_buffers` 128 MB and `work_mem` 4 MB, warm cache, on Windows 11 Pro (build 26200).
Python 3.11.0 ran the benchmark client. CPU and memory details were not recorded.
**Compare the ratios, not the absolute milliseconds**: results vary by machine and workload.

## Method

* Each time is the **median of 7 runs** of `EXPLAIN (ANALYZE)` after 2 warm-up runs (server-side time, no network).
* Before and after run on the same data after `ANALYZE`.
* A rewritten query must return **exactly the same rows** (checked with `EXCEPT` in both directions) or the benchmark aborts.
* Each experiment measures a controlled A/B: it removes the specific optimization under test for the baseline, applies that optimization, then restores the production state in cleanup. Other production settings and indexes stay constant.
* In particular E10/E11 both start with no `ticket.created_at` index; the original production BRIN index is restored after each experiment.
* E1/E2 compare the original analytical SQL with the deployed `v_booking_funnel` view and `upcoming_trip_availability()` function.
* Re-run everything: `make benchmark` (`scripts/benchmark.py`, experiments defined in `scripts/experiments.py`).
* Full before/after plans are in `docs/benchmarks/explain_plans.txt`; timings of all 28 queries in `docs/benchmarks/scan_results.txt`.

## Query scan (the 8 slowest original SQL queries)

These are timings of the original queries from `sql/queries.sql` with the production schema and its indexes enabled. They are not a no-optimization baseline; the controlled before/after comparisons are the E1-E11 experiments below.

| Query | Median ms | Buffers read | Question |
|---|---:|---:|---|
| Q17 | 680.8 | 709,915 | Whole funnel: created -> paid -> travelled -> reviewed |
| Q24 | 371.6 | 4,243 | Seat utilisation of completed trips per vehicle model |
| Q09 | 358.5 | 4,115 | Upcoming trips (next 14 days) that are almost sold out (< 10% free) |
| Q05 | 302.7 | 2,947 | Top 10 customers by spend with DENSE_RANK |
| Q04 | 260.1 | 1,917 | Refund rate and refunded money per provider (worst 15) |
| Q03 | 215.9 | 2,523 | Monthly revenue per trip type with month-over-month growth (LAG window) |
| Q15 | 214.6 | 1,712 | How fast do people pay? Percentiles of seconds from booking to payment |
| Q06 | 206.4 | 2,480 | Customer value quartiles (NTILE) and each quartile's share of revenue |

The other 20 queries ran below 206.4 ms. The full list with techniques is in `QUERY_CATALOG.md`.

## Experiments

| # | change | before (ms) | after (ms) | speed-up | buffers before -> after | extra size |
|---|---|---:|---:|---:|---|---|
| E1 | Q17 funnel: 3 correlated EXISTS -> deployed set-based view | 1,093.8 | 293.9 | **3.7x** | 709,891 -> 3,611 | - |
| E2 | Q09 sold-out trips: full availability view -> deployed trip-filtered function | 392.5 | 83.3 | **4.7x** | 4,115 -> 54,954 | - |
| E3 | Q24 utilisation: capacity from vehicle instead of counting 323k seat rows (rewrite; relies on seats = capacity) | 396.8 | 332.5 | **1.2x** | 4,243 -> 1,756 | - |
| E4 | Q03 monthly revenue: live tables -> materialized view mv_daily_sales (stale until REFRESH) | 382.1 | 0.53 | **725.1x** | 2,523 -> 4 | - |
| E5 | Q05 top customers: covering partial index ticket(booking_id) INCLUDE (price_paid) WHERE issued | 419.6 | 296.3 | **1.4x** | 2,947 -> 1,617 | 2584 kB |
| E6 | Q11 payment mix: covering partial index payment(booking_id) INCLUDE (method) WHERE success | 394.7 | 349.1 | **1.1x** | 1,712 -> 1,712 | 2080 kB |
| E7 | Q05 with work_mem 4MB -> 64MB (session setting, no schema change) | 304.7 | 277.1 | **1.1x** | 2,947 -> 2,947 | - |
| E8 | 'My bookings' lookup: WITHOUT vs WITH ix_booking_user (stage-4 index) | 1.09 | 0.04 | **26.0x** | 304 -> 13 | 2096 kB |
| E9 | Expiry scan (BR2): WITHOUT vs WITH partial index ix_booking_pending_exp (stage-4 index) | 15.4 | 0.04 | **374.9x** | 816 -> 7 | 16 kB |
| E10 | Tickets of the last 7 days: no date index -> B-tree index | 49.7 | 3.74 | **13.3x** | 1,664 -> 169 | 2040 kB |
| E11 | Tickets of the last 7 days: no date index -> BRIN index (tiny, needs physical order) | 60.2 | 7.38 | **8.2x** | 1,664 -> 258 | 24 kB |

### What the results mean

* **Diagnose first.** The two slowest queries had precise causes visible in the plan:
  * **Q17** ran three correlated sub-queries per booking (about 67,000 bookings) and read **709,891 buffers**. The deployed set-based view cut the reads to **3,611** (E1).
  * **Q09** joined the view `v_trip_availability`, which aggregates *every* seat of *every* trip before the interesting trips are picked. The deployed `upcoming_trip_availability()` function filters trips first and was **4.7x** faster, while buffer reads rose to 54,954 (E2).
* **Time is not the only measure.** E1 reads about 197x fewer blocks and is 3.7x faster; E2 is faster but reads more blocks. Look at both.
* **A materialized view wins by orders of magnitude** (E4, 725x) when slightly stale data is acceptable; refresh with `refresh_sales_report()`.
* **The indexes from the design stage matter** (E8, E9: the lookups were 26x and 375x slower without them) even on this database. At production size the gap may grow with the table.
* **B-tree vs BRIN:** with no `ticket.created_at` index in either baseline, B-tree reduced the 7-day query from 49.7 to 3.74 ms (E10, 13.3x); BRIN reduced it from 60.2 to 7.38 ms (E11, 8.2x) at 24 kB versus 2,040 kB for B-tree.
* **Negative results are results.** The covering indexes (E5, E6: about 1.1-1.4x for about 2 MB each plus slower inserts) and larger `work_mem` (E7: 1.1x) were **rejected**.

## What was adopted (`sql/optimize.sql`)

| Adopted | From |
|---|---|
| BRIN indexes on `created_at` of `booking`, `ticket`, `payment`, `refund` | E10 / E11 |
| `refresh_sales_report()` for the materialized view | E4 |
| `v_booking_funnel` (set-based funnel) | E1 |
| `upcoming_trip_availability()` | E2 |

## Caveats

* Timings used a warm cache on a 155 MB database; cold-cache and larger-data results will differ.
* E3 (`vehicle.capacity` instead of counting seat rows) is correct only while every trip has all its seats, which verify rule 02 guarantees; it was therefore **not** adopted into the schema.
* Row-Level Security adds a cost: a customer query without any `booking_id` filter scans the table (see `DESIGN.md`, limitations).
