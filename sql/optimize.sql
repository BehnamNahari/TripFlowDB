BEGIN;

-- BRIN: ~24 kB instead of ~2 MB per index.  Works because these tables are
-- append-only, so created_at follows the physical row order.
CREATE INDEX IF NOT EXISTS brin_booking_created ON booking USING brin (created_at);
CREATE INDEX IF NOT EXISTS brin_ticket_created  ON ticket  USING brin (created_at);
CREATE INDEX IF NOT EXISTS brin_payment_created ON payment USING brin (created_at);
CREATE INDEX IF NOT EXISTS brin_refund_created  ON refund  USING brin (created_at);

-- Materialized view refresh without blocking readers (needs ux_mv_daily_sales)
CREATE OR REPLACE FUNCTION refresh_sales_report() RETURNS void
LANGUAGE sql AS $$ REFRESH MATERIALIZED VIEW CONCURRENTLY mv_daily_sales $$;
-- schedule:  SELECT cron.schedule('refresh-sales', '*/15 * * * *', 'SELECT refresh_sales_report()');

-- The funnel without three correlated sub-queries (709k -> 3.6k buffer reads)
CREATE OR REPLACE VIEW v_booking_funnel AS
WITH paid AS (SELECT DISTINCT booking_id FROM payment WHERE status = 'success'),
     trav AS (SELECT DISTINCT t.booking_id FROM ticket t JOIN trip tr USING (trip_id)
               WHERE t.status = 'issued' AND tr.arrival_time <= now()),
     rev  AS (SELECT booking_id FROM review)
SELECT count(*)                AS created,
       count(paid.booking_id)  AS paid,
       count(trav.booking_id)  AS travelled,
       count(rev.booking_id)   AS reviewed
  FROM booking b
  LEFT JOIN paid USING (booking_id)
  LEFT JOIN trav USING (booking_id)
  LEFT JOIN rev  USING (booking_id);

-- Seat availability only for the trips we ask about.  v_trip_availability
-- aggregates EVERY seat of EVERY trip before it can be joined (a view with
-- GROUP BY is not filtered early when it is joined, not just looked up);
-- this function narrows the trips first.
CREATE OR REPLACE FUNCTION upcoming_trip_availability(p_from TIMESTAMPTZ, p_to TIMESTAMPTZ)
RETURNS TABLE (trip_id BIGINT, trip_type TEXT, departure_time TIMESTAMPTZ, route_id BIGINT,
               total_seats BIGINT, available_seats BIGINT)
LANGUAGE sql STABLE AS $$
    SELECT tr.trip_id, tr.trip_type, tr.departure_time, tr.route_id,
           count(*), count(*) FILTER (WHERE t.ticket_id IS NULL)
      FROM trip tr
      JOIN trip_seat ts ON ts.trip_id = tr.trip_id
      LEFT JOIN ticket t ON t.trip_seat_id = ts.trip_seat_id AND t.status IN ('reserved','issued')
     WHERE tr.status = 'scheduled' AND tr.departure_time BETWEEN p_from AND p_to
     GROUP BY tr.trip_id
$$;

COMMIT;
