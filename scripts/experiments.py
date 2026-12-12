
Q24_REWRITE = """
WITH cap AS (
    SELECT v.model, tr.trip_type, sum(v.capacity) AS seats
      FROM trip tr JOIN vehicle v USING (vehicle_id)
     WHERE tr.status = 'completed' GROUP BY 1, 2),
sold AS (
    SELECT v.model, tr.trip_type, count(*) AS sold
      FROM ticket t JOIN trip tr USING (trip_id) JOIN vehicle v USING (vehicle_id)
     WHERE tr.status = 'completed' AND t.status = 'issued' AND t.trip_seat_id IS NOT NULL
     GROUP BY 1, 2)
SELECT cap.trip_type, cap.model, cap.seats, COALESCE(sold.sold, 0) AS sold,
       round(100.0 * COALESCE(sold.sold, 0) / cap.seats, 1) AS utilization_pct
  FROM cap LEFT JOIN sold USING (model, trip_type)
 ORDER BY 1, 5 DESC
"""

Q03_FROM_MV = """
WITH m AS (
    SELECT date_trunc('month', sale_date)::date AS month, trip_type, sum(gross_amount) AS revenue
      FROM mv_daily_sales GROUP BY 1, 2)
SELECT month, trip_type, revenue,
       round(100.0 * (revenue - lag(revenue) OVER w) / NULLIF(lag(revenue) OVER w, 0), 1) AS growth_pct
  FROM m WINDOW w AS (PARTITION BY trip_type ORDER BY month)
 ORDER BY trip_type, month
"""

EXPERIMENTS = [
  dict(id="E1", title="Q17 funnel: correlated EXISTS -> deployed set-based view",
       query="Q17", sql_after="SELECT * FROM v_booking_funnel", apply=[]),

  dict(id="E2", title="Q09 sold-out trips: filter trips BEFORE aggregating seats instead of through the view",
       query="Q09",
       sql_after="""
SELECT tr.trip_id, tr.trip_type, tr.departure_time, so.name AS origin, sd.name AS destination,
       a.total_seats AS total, a.available_seats AS available,
       round(100.0 * a.available_seats / a.total_seats, 1) AS pct_free
  FROM upcoming_trip_availability(now(), now() + interval '14 days') a
  JOIN trip tr    USING (trip_id)
  JOIN route r    ON r.route_id = a.route_id
  JOIN station so ON so.station_id = r.origin_station_id
  JOIN station sd ON sd.station_id = r.destination_station_id
 WHERE a.available_seats * 10 < a.total_seats
 ORDER BY pct_free, tr.departure_time, tr.trip_id
 LIMIT 15
""",
       apply=[]),

  dict(id="E3", title="Q24 utilisation: capacity from vehicle instead of counting 323k seat rows (rewrite; relies on seats = capacity)",
       query="Q24", sql_after=Q24_REWRITE, apply=[]),

  dict(id="E4", title="Q03 monthly revenue: live tables -> materialized view mv_daily_sales (stale until REFRESH)",
       query="Q03", sql_after=Q03_FROM_MV, apply=[]),

  dict(id="E5", title="Q05 top customers: covering partial index ticket(booking_id) INCLUDE (price_paid) WHERE issued",
       query="Q05",
       apply=["CREATE INDEX ix_tmp_ticket_cov ON ticket (booking_id) INCLUDE (price_paid) WHERE status = 'issued'",
              "VACUUM (ANALYZE) ticket"],
       cleanup=["DROP INDEX IF EXISTS ix_tmp_ticket_cov"],
       size_sql="SELECT pg_size_pretty(pg_relation_size('ix_tmp_ticket_cov'))"),

  dict(id="E6", title="Q11 payment mix: covering partial index payment(booking_id) INCLUDE (method) WHERE success",
       query="Q11",
       apply=["CREATE INDEX ix_tmp_payment_cov ON payment (booking_id) INCLUDE (method) WHERE status = 'success'",
              "VACUUM (ANALYZE) payment"],
       cleanup=["DROP INDEX IF EXISTS ix_tmp_payment_cov"],
       size_sql="SELECT pg_size_pretty(pg_relation_size('ix_tmp_payment_cov'))"),

  dict(id="E7", title="Q05 with work_mem 4MB -> 64MB (session setting, no schema change)",
       query="Q05", apply=["SET work_mem = '64MB'"], cleanup=["RESET work_mem"]),

  dict(id="E8", title="'My bookings' lookup: WITHOUT vs WITH ix_booking_user (stage-4 index)",
       sql="SELECT booking_id, created_at, status, total_amount FROM booking WHERE user_id = 10 ORDER BY created_at DESC LIMIT 10",
       setup_before=["DROP INDEX IF EXISTS ix_booking_user"],
       apply=["CREATE INDEX ix_booking_user ON booking (user_id, created_at DESC)"],
       cleanup=["CREATE INDEX IF NOT EXISTS ix_booking_user ON booking (user_id, created_at DESC)"],
       size_sql="SELECT pg_size_pretty(pg_relation_size('ix_booking_user'))"),

  dict(id="E9", title="Expiry scan (BR2): WITHOUT vs WITH partial index ix_booking_pending_exp (stage-4 index)",
       sql="SELECT booking_id FROM booking WHERE status = 'pending' AND expires_at <= now() + interval '1 hour'",
       setup_before=["DROP INDEX IF EXISTS ix_booking_pending_exp"],
       apply=["CREATE INDEX ix_booking_pending_exp ON booking (expires_at) WHERE status = 'pending'"],
       cleanup=["CREATE INDEX IF NOT EXISTS ix_booking_pending_exp ON booking (expires_at) WHERE status = 'pending'"],
       size_sql="SELECT pg_size_pretty(pg_relation_size('ix_booking_pending_exp'))"),

  dict(id="E10", title="Tickets of the last 7 days: no date index -> B-tree index",
       sql="SELECT count(*), sum(price_paid) FROM ticket WHERE created_at >= now() - interval '7 days'",
       setup_before=["DROP INDEX IF EXISTS brin_ticket_created"],
       apply=["CREATE INDEX ix_tmp_ticket_created_btree ON ticket (created_at)"],
       cleanup=["DROP INDEX IF EXISTS ix_tmp_ticket_created_btree",
                "CREATE INDEX IF NOT EXISTS brin_ticket_created ON ticket USING brin (created_at)"],
       size_sql="SELECT pg_size_pretty(pg_relation_size('ix_tmp_ticket_created_btree'))"),

  dict(id="E11", title="Tickets of the last 7 days: no date index -> BRIN index (tiny, needs physical order)",
       sql="SELECT count(*), sum(price_paid) FROM ticket WHERE created_at >= now() - interval '7 days'",
       setup_before=["DROP INDEX IF EXISTS brin_ticket_created"],
       apply=["CREATE INDEX ix_tmp_ticket_created_brin ON ticket USING brin (created_at)"],
       cleanup=["DROP INDEX IF EXISTS ix_tmp_ticket_created_brin",
                "CREATE INDEX IF NOT EXISTS brin_ticket_created ON ticket USING brin (created_at)"],
       size_sql="SELECT pg_size_pretty(pg_relation_size('ix_tmp_ticket_created_brin'))"),
]
