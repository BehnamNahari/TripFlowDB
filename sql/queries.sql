-- Q01 | Search: Tehran -> Mashhad on the day of its next trip (the main user feature)
SELECT * FROM search_trips(
    (SELECT city_id FROM city WHERE name_en = 'Tehran'),
    (SELECT city_id FROM city WHERE name_en = 'Mashhad'),
    (SELECT (min(t.departure_time) AT TIME ZONE 'Asia/Tehran')::date
       FROM trip t
       JOIN route r    USING (route_id)
       JOIN station so ON so.station_id = r.origin_station_id
       JOIN station sd ON sd.station_id = r.destination_station_id
      WHERE so.city_id = (SELECT city_id FROM city WHERE name_en = 'Tehran')
        AND sd.city_id = (SELECT city_id FROM city WHERE name_en = 'Mashhad')
        AND t.status = 'scheduled' AND t.departure_time > now()));

-- Q02 | Top 10 busiest routes in the last 90 days
SELECT so.name AS origin, sd.name AS destination, tr.trip_type,
       count(*) AS tickets, sum(t.price_paid) AS revenue
  FROM ticket t
  JOIN trip tr   USING (trip_id)
  JOIN route r   USING (route_id)
  JOIN station so ON so.station_id = r.origin_station_id
  JOIN station sd ON sd.station_id = r.destination_station_id
 WHERE t.status = 'issued'
   AND tr.departure_time >= now() - interval '90 days' AND tr.departure_time < now()
 GROUP BY 1, 2, 3
 ORDER BY tickets DESC
 LIMIT 10;

-- Q03 | Monthly revenue per trip type with month-over-month growth (LAG window)
WITH m AS (
    SELECT date_trunc('month', b.created_at AT TIME ZONE 'Asia/Tehran')::date AS month,
           tr.trip_type, sum(t.price_paid) AS revenue
      FROM ticket t JOIN booking b USING (booking_id) JOIN trip tr USING (trip_id)
     WHERE t.status = 'issued'
     GROUP BY 1, 2)
SELECT month, trip_type, revenue,
       round(100.0 * (revenue - lag(revenue) OVER w) / NULLIF(lag(revenue) OVER w, 0), 1) AS growth_pct
  FROM m WINDOW w AS (PARTITION BY trip_type ORDER BY month)
 ORDER BY trip_type, month;

-- Q04 | Refund rate and refunded money per provider (worst 15)
SELECT p.name, p.provider_type,
       count(*) FILTER (WHERE t.status IN ('issued','refunded')) AS sold,
       count(*) FILTER (WHERE t.status = 'refunded')             AS refunded,
       round(100.0 * count(*) FILTER (WHERE t.status = 'refunded')
             / NULLIF(count(*) FILTER (WHERE t.status IN ('issued','refunded')), 0), 1) AS refund_rate_pct,
       COALESCE(sum(r.refund_amount), 0) AS refund_total
  FROM ticket t
  JOIN trip tr    USING (trip_id)
  JOIN vehicle v  USING (vehicle_id)
  JOIN provider p USING (provider_id)
  LEFT JOIN refund r ON r.ticket_id = t.ticket_id
 GROUP BY p.provider_id, p.name, p.provider_type
 ORDER BY refund_rate_pct DESC NULLS LAST
 LIMIT 15;

-- Q05 | Top 10 customers by spend with DENSE_RANK
SELECT u.user_id, u.first_name || ' ' || u.last_name AS customer,
       count(DISTINCT b.booking_id) AS bookings, sum(t.price_paid) AS spend,
       dense_rank() OVER (ORDER BY sum(t.price_paid) DESC) AS spend_rank
  FROM app_user u
  JOIN booking b ON b.user_id = u.user_id
  JOIN ticket t  ON t.booking_id = b.booking_id
 WHERE t.status = 'issued'
 GROUP BY u.user_id
 ORDER BY spend DESC
 LIMIT 10;

-- Q06 | Customer value quartiles (NTILE) and each quartile's share of revenue
WITH spend AS (
    SELECT b.user_id, sum(t.price_paid) AS total
      FROM booking b JOIN ticket t USING (booking_id)
     WHERE t.status = 'issued' GROUP BY 1),
seg AS (SELECT user_id, total, ntile(4) OVER (ORDER BY total DESC) AS q FROM spend)
SELECT q AS quartile, count(*) AS customers, min(total) AS min_spend,
       round(avg(total)) AS avg_spend, max(total) AS max_spend,
       round(100.0 * sum(total) / sum(sum(total)) OVER (), 1) AS pct_of_revenue
  FROM seg GROUP BY q ORDER BY q;

-- Q07 | Daily revenue, running total and 7-day moving average (last 30 days)
WITH d AS (
    SELECT (b.created_at AT TIME ZONE 'Asia/Tehran')::date AS day, sum(t.price_paid) AS revenue
      FROM ticket t JOIN booking b USING (booking_id)
     WHERE t.status = 'issued' AND b.created_at >= now() - interval '30 days'
     GROUP BY 1)
SELECT day, revenue,
       sum(revenue) OVER (ORDER BY day) AS running_total,
       round(avg(revenue) OVER (ORDER BY day ROWS BETWEEN 6 PRECEDING AND CURRENT ROW)) AS moving_avg_7d
  FROM d ORDER BY day;

-- Q08 | Average rating per provider (>= 50 reviews), ranked inside its type
WITH rv AS (
    SELECT DISTINCT ON (r.review_id) r.review_id, r.rating, v.provider_id
      FROM review r
      JOIN ticket t   ON t.booking_id = r.booking_id
      JOIN trip tr    ON tr.trip_id = t.trip_id
      JOIN vehicle v  ON v.vehicle_id = tr.vehicle_id
     ORDER BY r.review_id)
SELECT p.provider_type, p.name, count(*) AS reviews, round(avg(rating), 2) AS avg_rating,
       rank() OVER (PARTITION BY p.provider_type ORDER BY avg(rating) DESC) AS rank_in_type
  FROM rv JOIN provider p USING (provider_id)
 GROUP BY p.provider_id, p.provider_type, p.name
HAVING count(*) >= 50
 ORDER BY provider_type, rank_in_type;

-- Q09 | Upcoming trips (next 14 days) that are almost sold out (< 10% free)
SELECT tr.trip_id, tr.trip_type, tr.departure_time, so.name AS origin, sd.name AS destination,
       sum(a.total_seats) AS total, sum(a.available_seats) AS available,
       round(100.0 * sum(a.available_seats) / sum(a.total_seats), 1) AS pct_free
  FROM trip tr
  JOIN v_trip_availability a USING (trip_id)
  JOIN route r    USING (route_id)
  JOIN station so ON so.station_id = r.origin_station_id
  JOIN station sd ON sd.station_id = r.destination_station_id
 WHERE tr.status = 'scheduled' AND tr.departure_time BETWEEN now() AND now() + interval '14 days'
 GROUP BY tr.trip_id, so.name, sd.name
HAVING sum(a.available_seats) * 10 < sum(a.total_seats)
 ORDER BY pct_free, tr.departure_time, tr.trip_id
 LIMIT 15;

-- Q10 | Coupon effectiveness: uses, total and average discount, revenue
SELECT c.code, c.discount_type, count(*) AS uses,
       sum(b.discount_amount) AS total_discount, round(avg(b.discount_amount)) AS avg_discount,
       sum(b.total_amount) AS revenue_after_discount
  FROM coupon c
  JOIN coupon_usage cu USING (coupon_id)
  JOIN booking b       USING (booking_id)
 WHERE b.status = 'confirmed'
 GROUP BY c.coupon_id, c.code, c.discount_type
 ORDER BY total_discount DESC
 LIMIT 10;

-- Q11 | Payment mix per month: wallet only / gateway only / mixed
WITH bm AS (
    SELECT b.booking_id, date_trunc('month', b.created_at)::date AS month,
           bool_or(p.method = 'wallet') AS uses_wallet, bool_or(p.method = 'gateway') AS uses_gateway
      FROM booking b JOIN payment p USING (booking_id)
     WHERE p.status = 'success' GROUP BY 1, 2)
SELECT month, count(*) AS paid_bookings,
       count(*) FILTER (WHERE uses_wallet AND NOT uses_gateway)  AS wallet_only,
       count(*) FILTER (WHERE uses_gateway AND NOT uses_wallet)  AS gateway_only,
       count(*) FILTER (WHERE uses_wallet AND uses_gateway)      AS mixed
  FROM bm GROUP BY month ORDER BY month;

-- Q12 | Idle money: wallets with >= 10M Rial and no booking in 90 days (anti-join)
SELECT w.user_id, w.balance,
       (SELECT max(b.created_at) FROM booking b WHERE b.user_id = w.user_id) AS last_booking
  FROM wallet w
 WHERE w.balance >= 10000000
   AND NOT EXISTS (SELECT 1 FROM booking b
                    WHERE b.user_id = w.user_id AND b.created_at >= now() - interval '90 days')
 ORDER BY w.balance DESC
 LIMIT 20;

-- Q13 | Which departure hours sell best, per trip type (share inside the type)
SELECT tr.trip_type, extract(hour FROM tr.departure_time AT TIME ZONE 'Asia/Tehran')::int AS hour,
       count(*) AS tickets,
       round(100.0 * count(*) / sum(count(*)) OVER (PARTITION BY tr.trip_type), 1) AS pct
  FROM ticket t JOIN trip tr USING (trip_id)
 WHERE t.status = 'issued'
 GROUP BY 1, 2 ORDER BY 1, 3 DESC;

-- Q14 | Passenger category mix (adult / child / infant) per trip type
SELECT tr.trip_type, t.passenger_category, count(*) AS tickets,
       round(100.0 * count(*) / sum(count(*)) OVER (PARTITION BY tr.trip_type), 1) AS pct
  FROM ticket t JOIN trip tr USING (trip_id)
 WHERE t.status IN ('issued','refunded')
 GROUP BY 1, 2 ORDER BY 1, 2;

-- Q15 | How fast do people pay? Percentiles of seconds from booking to payment
SELECT p.method, count(*) AS payments,
       round(percentile_cont(0.5)  WITHIN GROUP (ORDER BY extract(epoch FROM p.paid_at - b.created_at))::numeric) AS p50_sec,
       round(percentile_cont(0.9)  WITHIN GROUP (ORDER BY extract(epoch FROM p.paid_at - b.created_at))::numeric) AS p90_sec,
       round(percentile_cont(0.99) WITHIN GROUP (ORDER BY extract(epoch FROM p.paid_at - b.created_at))::numeric) AS p99_sec
  FROM payment p JOIN booking b USING (booking_id)
 WHERE p.status = 'success'
 GROUP BY p.method;

-- Q16 | Weekly conversion: share of bookings confirmed / expired / cancelled (12 weeks)
SELECT date_trunc('week', created_at)::date AS week, count(*) AS created,
       round(100.0 * count(*) FILTER (WHERE status = 'confirmed') / count(*), 1) AS confirmed_pct,
       round(100.0 * count(*) FILTER (WHERE status = 'expired')   / count(*), 1) AS expired_pct,
       round(100.0 * count(*) FILTER (WHERE status = 'cancelled') / count(*), 1) AS cancelled_pct
  FROM booking
 WHERE created_at >= now() - interval '12 weeks'
 GROUP BY 1 ORDER BY 1;

-- Q17 | Whole funnel: created -> paid -> travelled -> reviewed
SELECT count(*) AS created,
       count(*) FILTER (WHERE EXISTS (SELECT 1 FROM payment p
                                       WHERE p.booking_id = b.booking_id AND p.status = 'success')) AS paid,
       count(*) FILTER (WHERE EXISTS (SELECT 1 FROM ticket t JOIN trip tr USING (trip_id)
                                       WHERE t.booking_id = b.booking_id AND t.status = 'issued'
                                         AND tr.arrival_time <= now())) AS travelled,
       count(*) FILTER (WHERE EXISTS (SELECT 1 FROM review r WHERE r.booking_id = b.booking_id)) AS reviewed
  FROM booking b;

-- Q18 | Loyal customers: >= 3 confirmed bookings and the average gap between them
WITH g AS (
    SELECT user_id, created_at,
           created_at - lag(created_at) OVER (PARTITION BY user_id ORDER BY created_at) AS gap
      FROM booking WHERE status = 'confirmed')
SELECT user_id, count(*) AS bookings,
       round(avg(extract(epoch FROM gap) / 86400)::numeric, 1) AS avg_days_between
  FROM g GROUP BY user_id HAVING count(*) >= 3
 ORDER BY bookings DESC, user_id LIMIT 15;

-- Q19 | One-stop flights (next 14 days) between cities WITHOUT a direct route; layover 1-8h
WITH leg AS (
    SELECT tr.trip_id, tr.departure_time, tr.arrival_time,
           so.city_id AS from_city, so.station_id AS from_station,
           sd.city_id AS to_city,   sd.station_id AS to_station
      FROM trip tr
      JOIN route r    USING (route_id)
      JOIN station so ON so.station_id = r.origin_station_id
      JOIN station sd ON sd.station_id = r.destination_station_id
     WHERE tr.trip_type = 'flight' AND tr.status = 'scheduled'
       AND tr.departure_time BETWEEN now() AND now() + interval '14 days')
SELECT cf.name_en AS origin, cv.name_en AS via, ct.name_en AS destination,
       a.trip_id AS leg1, b.trip_id AS leg2, a.departure_time, b.arrival_time,
       b.departure_time - a.arrival_time AS layover
  FROM leg a
  JOIN leg b   ON b.from_station = a.to_station
              AND b.departure_time BETWEEN a.arrival_time + interval '1 hour' AND a.arrival_time + interval '8 hours'
  JOIN city cf ON cf.city_id = a.from_city
  JOIN city cv ON cv.city_id = a.to_city
  JOIN city ct ON ct.city_id = b.to_city
 WHERE cf.city_id <> ct.city_id
   AND NOT EXISTS (SELECT 1 FROM route r2
                     JOIN station s1 ON s1.station_id = r2.origin_station_id
                     JOIN station s2 ON s2.station_id = r2.destination_station_id
                    WHERE s1.station_type = 'airport' AND s1.city_id = cf.city_id AND s2.city_id = ct.city_id)
 ORDER BY a.departure_time
 LIMIT 15;

-- Q20 | Recursive CTE: cities reachable from Zahedan by bus within 2 hops
WITH RECURSIVE net AS (
    SELECT r.destination_station_id AS station_id, r.distance_km AS km, 1 AS hops,
           ARRAY[r.origin_station_id, r.destination_station_id] AS path
      FROM route r
     WHERE r.origin_station_id = (SELECT s.station_id FROM station s JOIN city c USING (city_id)
                                   WHERE c.name_en = 'Zahedan' AND s.station_type = 'bus_terminal')
    UNION ALL
    SELECT r.destination_station_id, n.km + r.distance_km, n.hops + 1, n.path || r.destination_station_id
      FROM net n JOIN route r ON r.origin_station_id = n.station_id
     WHERE n.hops < 2 AND NOT r.destination_station_id = ANY (n.path))
SELECT c.name_en AS reachable_city, min(km) AS shortest_km, min(hops) AS min_hops
  FROM net JOIN station s USING (station_id) JOIN city c USING (city_id)
 GROUP BY 1 ORDER BY min_hops, shortest_km LIMIT 15;

-- Q21 | Support: messages and hours to last reply per subject (LATERAL)
SELECT sc.subject, count(*) AS cases, round(avg(m.msgs), 1) AS avg_messages,
       round(avg(extract(epoch FROM m.last_msg - sc.created_at) / 3600)::numeric, 1) AS avg_hours_to_last_reply
  FROM support_case sc
  JOIN LATERAL (SELECT count(*) AS msgs, max(sent_at) AS last_msg
                  FROM support_message WHERE case_id = sc.case_id) m ON true
 WHERE sc.status IN ('resolved','closed')
 GROUP BY sc.subject ORDER BY cases DESC;

-- Q22 | Revenue by provider type and provider with subtotals (ROLLUP)
SELECT p.provider_type, p.name AS provider, sum(t.price_paid) AS revenue, count(*) AS tickets
  FROM ticket t
  JOIN trip tr    USING (trip_id)
  JOIN vehicle v  USING (vehicle_id)
  JOIN provider p USING (provider_id)
 WHERE t.status = 'issued'
 GROUP BY ROLLUP (p.provider_type, p.name)
 ORDER BY p.provider_type NULLS LAST, revenue DESC;

-- Q23 | Does price follow distance? Average price per km and correlation per type
SELECT tr.trip_type, round(avg(f.price / r.distance_km)) AS avg_price_per_km,
       round(corr(f.price, r.distance_km)::numeric, 3) AS corr_price_distance
  FROM trip_fare f JOIN trip tr USING (trip_id) JOIN route r USING (route_id)
 WHERE f.passenger_category = 'adult'
 GROUP BY 1;

-- Q24 | Seat utilisation of completed trips per vehicle model
WITH cap AS (
    SELECT v.model, tr.trip_type, count(*) AS seats
      FROM trip_seat s JOIN trip tr USING (trip_id) JOIN vehicle v USING (vehicle_id)
     WHERE tr.status = 'completed' GROUP BY 1, 2),
sold AS (
    SELECT v.model, tr.trip_type, count(*) AS sold
      FROM ticket t JOIN trip tr USING (trip_id) JOIN vehicle v USING (vehicle_id)
     WHERE tr.status = 'completed' AND t.status = 'issued' AND t.trip_seat_id IS NOT NULL
     GROUP BY 1, 2)
SELECT cap.trip_type, cap.model, cap.seats, COALESCE(sold.sold, 0) AS sold,
       round(100.0 * COALESCE(sold.sold, 0) / cap.seats, 1) AS utilization_pct
  FROM cap LEFT JOIN sold USING (model, trip_type)
 ORDER BY 1, 5 DESC;

-- Q25 | Audit trail of one booking (JSONB, partitioned audit_log)
SELECT created_at, table_name, record_id, action,
       old_data ->> 'status' AS old_status, new_data ->> 'status' AS new_status
  FROM audit_log
 WHERE table_name = 'booking'
   AND record_id = (SELECT record_id FROM audit_log WHERE table_name = 'booking' ORDER BY log_id LIMIT 1)
 ORDER BY created_at;

-- Q26 | Risk screen: users with >= 3 refunds + failed payments in the last 60 days
WITH rf AS (
    SELECT b.user_id, count(*) AS refunds
      FROM refund r JOIN ticket t USING (ticket_id) JOIN booking b USING (booking_id)
     WHERE r.created_at >= now() - interval '60 days' GROUP BY 1),
fp AS (
    SELECT b.user_id, count(*) AS failed
      FROM payment p JOIN booking b USING (booking_id)
     WHERE p.status = 'failed' AND p.created_at >= now() - interval '60 days' GROUP BY 1)
SELECT user_id, COALESCE(refunds, 0) AS refunds, COALESCE(failed, 0) AS failed_payments
  FROM rf FULL JOIN fp USING (user_id)
 WHERE COALESCE(refunds, 0) + COALESCE(failed, 0) >= 3
 ORDER BY 2 DESC, 3 DESC LIMIT 15;

-- Q27 | Top-N per group (LATERAL): 3 cheapest upcoming trips on each of the 5 busiest routes
WITH top_routes AS (
    SELECT tr.route_id, count(*) AS tickets
      FROM ticket t JOIN trip tr USING (trip_id)
     WHERE t.status = 'issued' GROUP BY 1 ORDER BY 2 DESC LIMIT 5)
SELECT so.name AS origin, sd.name AS destination, x.trip_id, x.departure_time, x.min_price
  FROM top_routes tp
  JOIN route r    ON r.route_id = tp.route_id
  JOIN station so ON so.station_id = r.origin_station_id
  JOIN station sd ON sd.station_id = r.destination_station_id
  JOIN LATERAL (
        SELECT t.trip_id, t.departure_time, min(f.price) AS min_price
          FROM trip t JOIN trip_fare f USING (trip_id)
         WHERE t.route_id = r.route_id AND t.status = 'scheduled' AND t.departure_time > now()
           AND f.passenger_category = 'adult'
         GROUP BY t.trip_id, t.departure_time
         ORDER BY min(f.price), t.departure_time LIMIT 3) x ON true
 ORDER BY tp.tickets DESC, x.min_price;

-- Q28 | "My bookings" page: last 10 bookings of one user with ticket count and route
SELECT b.booking_id, b.created_at, b.status, b.total_amount,
       count(t.ticket_id) AS tickets, min(so.name) AS origin, min(sd.name) AS destination
  FROM booking b
  JOIN ticket t   ON t.booking_id = b.booking_id
  JOIN trip tr    ON tr.trip_id = t.trip_id
  JOIN route r    ON r.route_id = tr.route_id
  JOIN station so ON so.station_id = r.origin_station_id
  JOIN station sd ON sd.station_id = r.destination_station_id
 WHERE b.user_id = (SELECT user_id FROM booking GROUP BY user_id ORDER BY count(*) DESC LIMIT 1)
 GROUP BY b.booking_id
 ORDER BY b.created_at DESC
 LIMIT 10;
