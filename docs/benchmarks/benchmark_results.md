# Stage 7 – before/after results

Median of 7 runs of EXPLAIN (ANALYZE) after 2 warm-ups; 105,254-ticket database; PostgreSQL 18.6 on Windows 11 Pro (build 26200), with Python 3.11.0 as the benchmark client. Hardware details were not recorded.
For E10/E11, the existing production BRIN index is dropped for the before measurement and restored after each experiment; both comparisons therefore start without a ticket `created_at` index. E1/E2 use the deployed `v_booking_funnel` view and `upcoming_trip_availability()` function as their after state.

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
