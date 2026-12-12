# Query Catalog

The 28 original queries of `sql/queries.sql`, measured with the production schema and its indexes enabled (not a no-optimization baseline). Times are the median of 7 runs after 2 warm-ups on the local demo database (105,254 tickets, 323,324 seats; PostgreSQL 18.6 on Windows 11 Pro build 26200). Python 3.11.0 ran the benchmark client. Hardware details were not recorded; compare ratios, not absolute values. Controlled before/after comparisons are in `PERFORMANCE.md`.

| # | Business question | SQL techniques | ms | rows |
|---|---|---|---:|---:|
| Q01 | Search: Tehran -> Mashhad on the day of its next trip (the main user feature) | function call, scalar subqueries | 3.5 | 1 |
| Q02 | Top 10 busiest routes in the last 90 days | multi-table JOIN, GROUP BY, date range | 120.7 | 10 |
| Q03 | Monthly revenue per trip type with month-over-month growth (LAG window) | CTE, window LAG, growth % | 215.9 | 18 |
| Q04 | Refund rate and refunded money per provider (worst 15) | FILTER, LEFT JOIN, HAVING | 260.1 | 15 |
| Q05 | Top 10 customers by spend with DENSE_RANK | DENSE_RANK over aggregate | 302.7 | 10 |
| Q06 | Customer value quartiles (NTILE) and each quartile's share of revenue | NTILE, window over aggregate | 206.4 | 4 |
| Q07 | Daily revenue, running total and 7-day moving average (last 30 days) | running total, moving average (ROWS frame) | 77.2 | 31 |
| Q08 | Average rating per provider (>= 50 reviews), ranked inside its type | DISTINCT ON, RANK PARTITION BY | 69.7 | 25 |
| Q09 | Upcoming trips (next 14 days) that are almost sold out (< 10% free) | view join, HAVING arithmetic | 358.5 | 14 |
| Q10 | Coupon effectiveness: uses, total and average discount, revenue | JOIN USING, aggregation | 29.4 | 10 |
| Q11 | Payment mix per month: wallet only / gateway only / mixed | bool_or, FILTER pivot | 205.0 | 6 |
| Q12 | Idle money: wallets with >= 10M Rial and no booking in 90 days (anti-join) | anti-join NOT EXISTS, correlated subquery | 36.0 | 20 |
| Q13 | Which departure hours sell best, per trip type (share inside the type) | window share of group | 174.2 | 35 |
| Q14 | Passenger category mix (adult / child / infant) per trip type | window share of group | 94.9 | 9 |
| Q15 | How fast do people pay? Percentiles of seconds from booking to payment | percentile_cont ordered-set aggregate | 214.6 | 2 |
| Q16 | Weekly conversion: share of bookings confirmed / expired / cancelled (12 weeks) | FILTER percentages by week | 69.9 | 13 |
| Q17 | Whole funnel: created -> paid -> travelled -> reviewed | correlated EXISTS inside FILTER | 680.8 | 1 |
| Q18 | Loyal customers: >= 3 confirmed bookings and the average gap between them | LAG per partition, HAVING | 129.5 | 15 |
| Q19 | One-stop flights (next 14 days) between cities WITHOUT a direct route; layover 1-8h | self-join on two legs, NOT EXISTS | 1.3 | 6 |
| Q20 | Recursive CTE: cities reachable from Zahedan by bus within 2 hops | WITH RECURSIVE graph walk, array path | 0.4 | 15 |
| Q21 | Support: messages and hours to last reply per subject (LATERAL) | LATERAL aggregate | 19.0 | 8 |
| Q22 | Revenue by provider type and provider with subtotals (ROLLUP) | ROLLUP subtotals | 188.7 | 29 |
| Q23 | Does price follow distance? Average price per km and correlation per type | corr() statistics | 12.9 | 3 |
| Q24 | Seat utilisation of completed trips per vehicle model | two CTEs, LEFT JOIN USING | 371.6 | 10 |
| Q25 | Audit trail of one booking (JSONB, partitioned audit_log) | JSONB operators, partitioned table | 0.1 | 3 |
| Q26 | Risk screen: users with >= 3 refunds + failed payments in the last 60 days | FULL JOIN of two CTEs | 81.3 | 15 |
| Q27 | Top-N per group (LATERAL): 3 cheapest upcoming trips on each of the 5 busiest routes | top-N per group with LATERAL + LIMIT | 71.7 | 15 |
| Q28 | "My bookings" page: last 10 bookings of one user with ticket count and route | OLTP lookup, GROUP BY on PK | 46.3 | 10 |
