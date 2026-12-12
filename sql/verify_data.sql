\pset pager off

WITH checks (name, violations) AS (
 SELECT '01 no seat has two active tickets (BR1)', (SELECT count(*) FROM (SELECT trip_seat_id FROM ticket WHERE status IN ('reserved','issued') AND trip_seat_id IS NOT NULL GROUP BY 1 HAVING count(*) > 1) x)
 UNION ALL SELECT '02 seats per trip = vehicle capacity (BR4)', (SELECT count(*) FROM trip t JOIN vehicle v USING (vehicle_id) WHERE (SELECT count(*) FROM trip_seat s WHERE s.trip_id = t.trip_id) <> v.capacity)
 UNION ALL SELECT '03 at most 9 active tickets per booking (BR6)', (SELECT count(*) FROM (SELECT booking_id FROM ticket WHERE status NOT IN ('cancelled','refunded') GROUP BY 1 HAVING count(*) > 9) x)
 UNION ALL SELECT '04 booking.subtotal = sum of ticket prices', (SELECT count(*) FROM booking b WHERE b.subtotal <> (SELECT sum(price_paid) FROM ticket t WHERE t.booking_id = b.booking_id))
 UNION ALL SELECT '05 issued/refunded bookings are fully paid', (SELECT count(*) FROM booking b WHERE EXISTS (SELECT 1 FROM ticket t WHERE t.booking_id = b.booking_id AND t.status IN ('issued','refunded')) AND (SELECT COALESCE(sum(amount),0) FROM payment p WHERE p.booking_id = b.booking_id AND p.status = 'success') <> b.total_amount)
 UNION ALL SELECT '06 wallet.balance = last ledger balance (BR10)', (SELECT count(*) FROM wallet w WHERE w.balance <> COALESCE((SELECT balance_after FROM wallet_transaction t WHERE t.wallet_id = w.wallet_id ORDER BY tx_id DESC LIMIT 1), 0))
 UNION ALL SELECT '07 ledger chain: balance_after = previous +/- amount', (SELECT count(*) FROM (SELECT balance_after - CASE WHEN tx_type = 'payment' THEN -amount ELSE amount END AS expected_prev, lag(balance_after, 1, 0) OVER (PARTITION BY wallet_id ORDER BY tx_id) AS prev FROM wallet_transaction) x WHERE expected_prev <> prev)
 UNION ALL SELECT '08 ledger time never goes backwards per wallet', (SELECT count(*) FROM (SELECT created_at, lag(created_at) OVER (PARTITION BY wallet_id ORDER BY tx_id) AS prev FROM wallet_transaction) x WHERE prev > created_at)
 UNION ALL SELECT '09 refund amount follows the formula (BR11)', (SELECT count(*) FROM refund r JOIN ticket t USING (ticket_id) JOIN booking b USING (booking_id) WHERE r.refund_amount <> floor(round(t.price_paid::numeric * b.total_amount / NULLIF(b.subtotal,0)) * (100 - r.penalty_percent) / 100))
 UNION ALL SELECT '10 refund penalty matches the policy table (BR11)', (SELECT count(*) FROM refund r JOIN ticket t USING (ticket_id) JOIN trip tr USING (trip_id) LEFT JOIN cancellation_policy p ON p.trip_type = tr.trip_type AND extract(epoch FROM tr.departure_time - r.created_at)/3600 >= p.min_hours_before AND (p.max_hours_before IS NULL OR extract(epoch FROM tr.departure_time - r.created_at)/3600 < p.max_hours_before) WHERE p.policy_id IS NULL OR p.penalty_percent <> r.penalty_percent)
 UNION ALL SELECT '11 reviews only for completed trips (BR13)', (SELECT count(*) FROM review rv JOIN booking b USING (booking_id) WHERE b.status <> 'confirmed' OR NOT EXISTS (SELECT 1 FROM ticket t JOIN trip tr USING (trip_id) WHERE t.booking_id = b.booking_id AND t.status = 'issued' AND tr.arrival_time <= now()))
 UNION ALL SELECT '12 coupon: per-user limit respected (BR9)', (SELECT count(*) FROM (SELECT 1 FROM coupon_usage cu JOIN coupon c USING (coupon_id) JOIN booking b USING (booking_id) WHERE b.status IN ('pending','confirmed') GROUP BY cu.coupon_id, cu.user_id, c.per_user_limit HAVING count(*) > c.per_user_limit) x)
 UNION ALL SELECT '13 coupon: total usage limit respected (BR8)', (SELECT count(*) FROM (SELECT 1 FROM coupon_usage cu JOIN coupon c USING (coupon_id) JOIN booking b USING (booking_id) WHERE b.status IN ('pending','confirmed') AND c.max_total_uses IS NOT NULL GROUP BY c.coupon_id, c.max_total_uses HAVING count(*) > c.max_total_uses) x)
 UNION ALL SELECT '14 coupon: used inside validity window, min purchase met', (SELECT count(*) FROM coupon_usage cu JOIN coupon c USING (coupon_id) JOIN booking b USING (booking_id) WHERE b.created_at NOT BETWEEN c.valid_from AND c.valid_to OR b.subtotal < c.min_purchase OR NOT c.is_active)
 UNION ALL SELECT '15 every trip has exactly its subtype row', (SELECT count(*) FROM trip t WHERE NOT EXISTS (SELECT 1 FROM flight_trip f WHERE f.trip_id = t.trip_id AND t.trip_type = 'flight') AND NOT EXISTS (SELECT 1 FROM train_trip f WHERE f.trip_id = t.trip_id AND t.trip_type = 'train') AND NOT EXISTS (SELECT 1 FROM bus_trip f WHERE f.trip_id = t.trip_id AND t.trip_type = 'bus'))
 UNION ALL SELECT '16 tickets are created before departure (BR3)', (SELECT count(*) FROM ticket t JOIN trip tr USING (trip_id) WHERE t.created_at >= tr.departure_time)
 UNION ALL SELECT '17 bookings are made after the user registered', (SELECT count(*) FROM booking b JOIN app_user u USING (user_id) WHERE b.created_at < u.created_at)
 UNION ALL SELECT '18 successful payments arrive inside the 15-min hold (BR2)', (SELECT count(*) FROM payment p JOIN booking b USING (booking_id) WHERE p.status = 'success' AND p.paid_at > b.created_at + interval '15 minutes')
 UNION ALL SELECT '19 no active ticket on a cancelled trip', (SELECT count(*) FROM ticket t JOIN trip tr USING (trip_id) WHERE tr.status = 'cancelled' AND t.status IN ('reserved','issued'))
 UNION ALL SELECT '20 passenger category = age on travel date (BR5)', (SELECT count(*) FROM ticket t JOIN passenger p USING (passenger_id) JOIN trip tr USING (trip_id) WHERE t.passenger_category <> passenger_category_at(p.birth_date, (tr.departure_time AT TIME ZONE 'Asia/Tehran')::date))
 UNION ALL SELECT '21 price_paid = trip_fare price (BR7)', (SELECT count(*) FROM ticket t LEFT JOIN trip_fare f ON f.trip_id = t.trip_id AND f.seat_class_id = t.seat_class_id AND f.passenger_category = t.passenger_category WHERE f.price IS NULL OR f.price <> t.price_paid)
 UNION ALL SELECT '22 seat class of ticket = class of the seat', (SELECT count(*) FROM ticket t JOIN trip_seat s USING (trip_seat_id) WHERE s.seat_class_id <> t.seat_class_id)
 UNION ALL SELECT '23 passengers belong to the booking owner', (SELECT count(*) FROM ticket t JOIN booking b USING (booking_id) JOIN passenger p USING (passenger_id) WHERE p.owner_user_id <> b.user_id)
 UNION ALL SELECT '24 every user has exactly one wallet and a role', (SELECT count(*) FROM app_user u WHERE (SELECT count(*) FROM wallet w WHERE w.user_id = u.user_id) <> 1 OR NOT EXISTS (SELECT 1 FROM user_role ur WHERE ur.user_id = u.user_id))
 UNION ALL SELECT '25 refunded tickets have a refund row', (SELECT count(*) FROM ticket t WHERE t.status = 'refunded' AND NOT EXISTS (SELECT 1 FROM refund r WHERE r.ticket_id = t.ticket_id))
 UNION ALL SELECT '26 booking status agrees with its tickets', (SELECT count(*) FROM booking b WHERE (b.status = 'confirmed' AND NOT EXISTS (SELECT 1 FROM ticket t WHERE t.booking_id = b.booking_id AND t.status = 'issued')) OR (b.status IN ('expired','cancelled') AND EXISTS (SELECT 1 FROM ticket t WHERE t.booking_id = b.booking_id AND t.status IN ('reserved','issued'))))
 UNION ALL SELECT '27 passwords never leak into audit_log', (SELECT count(*) FROM audit_log WHERE new_data ? 'password_hash' OR old_data ? 'password_hash')
 UNION ALL SELECT '28 pending bookings still inside their hold or awaiting cleanup', (SELECT count(*) FROM booking WHERE status = 'pending' AND expires_at IS NULL)
 UNION ALL SELECT '29 every table, view, column and function has a COMMENT (data dictionary)', (SELECT count(*) FROM (
     SELECT c.oid FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
      WHERE n.nspname = 'public' AND c.relkind IN ('r','p','v','m') AND NOT c.relispartition AND obj_description(c.oid, 'pg_class') IS NULL
     UNION ALL
     SELECT c.oid FROM pg_attribute a JOIN pg_class c ON c.oid = a.attrelid JOIN pg_namespace n ON n.oid = c.relnamespace
      WHERE n.nspname = 'public' AND c.relkind IN ('r','p','v','m') AND NOT c.relispartition AND a.attnum > 0 AND NOT a.attisdropped AND col_description(c.oid, a.attnum) IS NULL
     UNION ALL
     SELECT p.oid FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
      WHERE n.nspname IN ('public','api') AND p.prokind = 'f' AND obj_description(p.oid, 'pg_proc') IS NULL
        AND NOT EXISTS (SELECT 1 FROM pg_depend d WHERE d.classid = 'pg_proc'::regclass AND d.objid = p.oid AND d.deptype = 'e')) x)
)
SELECT CASE WHEN violations = 0 THEN 'PASS' ELSE 'FAIL' END AS result, name, violations
  FROM checks ORDER BY name;

\echo
\echo '=== Table sizes ==='
SELECT relname AS "table", to_char(n_live_tup, 'FM999,999,999') AS "rows", pg_size_pretty(pg_total_relation_size(relid)) AS total_size
  FROM pg_stat_user_tables
 WHERE schemaname = 'public' AND relname NOT LIKE 'audit_log_%'
 ORDER BY pg_total_relation_size(relid) DESC LIMIT 12;

\echo
\echo '=== Trips by type and status ==='
SELECT trip_type, status, count(*) FROM trip GROUP BY 1, 2 ORDER BY 1, 2;

\echo
\echo '=== Bookings and tickets by status ==='
SELECT 'booking' AS entity, status, count(*) FROM booking GROUP BY 2
UNION ALL SELECT 'ticket', status, count(*) FROM ticket GROUP BY 2 ORDER BY 1, 3 DESC;

\echo
\echo '=== Revenue (Rial) of issued tickets by trip type ==='
SELECT tr.trip_type, count(*) AS tickets, to_char(sum(t.price_paid), 'FM999,999,999,999,999') AS gross
  FROM ticket t JOIN trip tr USING (trip_id) WHERE t.status = 'issued' GROUP BY 1 ORDER BY 3 DESC;

\echo
\echo '=== Seat load factor of completed trips ==='
SELECT tr.trip_type,
       round(100.0 * count(DISTINCT t.trip_seat_id) FILTER (WHERE t.status IN ('issued','refunded','cancelled')) / NULLIF((SELECT count(*) FROM trip_seat s JOIN trip t2 USING (trip_id) WHERE t2.trip_type = tr.trip_type AND t2.status = 'completed'), 0), 1) AS pct_seats_ever_sold
  FROM ticket t JOIN trip tr USING (trip_id) WHERE tr.status = 'completed' GROUP BY 1;

\echo
\echo '=== Data time range ==='
SELECT min(departure_time)::date AS first_trip, max(departure_time)::date AS last_trip, count(*) AS trips FROM trip;
