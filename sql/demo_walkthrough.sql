\set ON_ERROR_STOP on
\pset pager off
\pset null '(null)'

\echo
\echo '#### 0. Setup (superuser): a demo coupon and some handles ####'
INSERT INTO coupon (code, discount_type, discount_value, max_discount, min_purchase, valid_from, valid_to, per_user_limit)
VALUES ('DEMO10', 'percent', 10, 5000000, 0, now() - interval '1 day', now() + interval '30 days', 1)
ON CONFLICT (code) DO UPDATE SET valid_from = EXCLUDED.valid_from, valid_to = EXCLUDED.valid_to, is_active = true;
SELECT 'demo' || floor(random() * 1e9)::bigint || '@example.com'              AS email \gset
SELECT '0999' || lpad(floor(random() * 1e7)::text, 7, '0')                    AS phone \gset
SELECT ur.user_id AS support_id FROM user_role ur JOIN role r USING (role_id) WHERE r.name = 'support' ORDER BY 1 LIMIT 1 \gset

\echo
\echo '#### 1. Customer registers and logs in (role app_api) ####'
SET ROLE app_api;
SELECT api.register_user(:'email', :'phone', 'CorrectHorse9!', 'Demo', 'Traveller') AS user_id \gset
SELECT api.login(:'email', 'CorrectHorse9!') = :user_id AS login_ok, api.login(:'email', 'wrong-password') IS NULL AS wrong_password_rejected;
-- the API tells the database who is calling (use set_config(..., true) inside a transaction when pooling)
SELECT set_config('app.user_id', :'user_id', false) AS acting_as;

\echo
\echo '#### 2. Customer saves three passengers: adult, child, infant ####'
INSERT INTO passenger (owner_user_id, first_name, last_name, national_id, birth_date, gender)
VALUES (:user_id, 'Demo', 'Traveller', '0012345678', '1990-05-20', 'male') RETURNING passenger_id AS p_adult \gset
INSERT INTO passenger (owner_user_id, first_name, last_name, national_id, birth_date, gender)
VALUES (:user_id, 'Sara', 'Traveller', '0087654321', (current_date - interval '6 years')::date, 'female') RETURNING passenger_id AS p_child \gset
INSERT INTO passenger (owner_user_id, first_name, last_name, national_id, birth_date, gender)
VALUES (:user_id, 'Baby', 'Traveller', '0011122233', (current_date - interval '1 year')::date, 'male') RETURNING passenger_id AS p_infant \gset

\echo
\echo '#### 3. Search Tehran -> Mashhad (any trip type) ####'
SELECT t.trip_id AS trip_id, a.seat_class_id AS klass, (t.departure_time AT TIME ZONE 'Asia/Tehran')::date AS day
  FROM trip t
  JOIN route r    USING (route_id)
  JOIN station so ON so.station_id = r.origin_station_id
  JOIN station sd ON sd.station_id = r.destination_station_id
  JOIN v_trip_availability a ON a.trip_id = t.trip_id
 WHERE so.city_id = (SELECT city_id FROM city WHERE name_en = 'Tehran')
   AND sd.city_id = (SELECT city_id FROM city WHERE name_en = 'Mashhad')
   AND t.status = 'scheduled' AND t.departure_time > now() + interval '3 days' AND a.available_seats >= 5
 ORDER BY t.departure_time, a.seat_class_id LIMIT 1 \gset
SELECT trip_type, provider, to_char(departure_time AT TIME ZONE 'Asia/Tehran', 'YYYY-MM-DD HH24:MI') AS departs_tehran_time,
       from_station, to_station, min_adult_price, available_seats
  FROM api.search_trips((SELECT city_id FROM city WHERE name_en = 'Tehran'),
                        (SELECT city_id FROM city WHERE name_en = 'Mashhad'), :'day');

\echo
\echo '#### 4. Book the trip for all three: seats are chosen and locked, fares depend on age ####'
SELECT api.create_booking(:trip_id, jsonb_build_array(
         jsonb_build_object('passenger_id', :p_adult,  'seat_class_id', :klass),
         jsonb_build_object('passenger_id', :p_child,  'seat_class_id', :klass),
         jsonb_build_object('passenger_id', :p_infant, 'seat_class_id', :klass))) AS booking_id \gset
SELECT booking_id, status, to_char(expires_at - now(), 'MI "min" SS "s"') AS hold_left, subtotal, total_amount FROM booking WHERE booking_id = :booking_id;
SELECT t.ticket_id, p.first_name, t.passenger_category, COALESCE(s.seat_number, '(no seat)') AS seat, t.price_paid, t.status
  FROM ticket t JOIN passenger p USING (passenger_id) LEFT JOIN trip_seat s USING (trip_seat_id)
 WHERE t.booking_id = :booking_id ORDER BY t.ticket_id;

\echo
\echo '#### 5. Apply coupon, then pay from the wallet (after the bank confirmed a top-up) ####'
SELECT api.apply_coupon(:booking_id, 'DEMO10') AS discount;
SELECT total_amount AS total FROM booking WHERE booking_id = :booking_id \gset
RESET ROLE;
SET ROLE payment_gateway;
SELECT public.wallet_deposit(:user_id, :total + 1000000) AS wallet_balance_after_topup;
RESET ROLE;
SET ROLE app_api;
SELECT api.pay_booking(:booking_id, :total) AS gateway_payment_needed;
SELECT booking_id, status, total_amount FROM booking WHERE booking_id = :booking_id;
SELECT t.ticket_number, p.first_name, t.status FROM ticket t JOIN passenger p USING (passenger_id) WHERE t.booking_id = :booking_id ORDER BY t.ticket_id;
SELECT tx_type, amount, balance_after FROM wallet_transaction ORDER BY tx_id;

\echo
\echo '#### 6. Customer cancels the adult ticket: penalty by hours left, refund to wallet ####'
SELECT ticket_id AS tk FROM ticket WHERE booking_id = :booking_id AND passenger_category = 'adult' \gset
SELECT api.cancel_ticket(:tk) AS refund_id \gset
SELECT penalty_percent, refund_amount, destination, status FROM refund WHERE refund_id = :refund_id;
SELECT balance AS wallet_balance FROM wallet;

\echo
\echo '#### 7. What the customer role can NOT do (the ERRORs below are the expected result) ####'
\set ON_ERROR_STOP off
-- no WHERE clause at all, yet only MY booking comes back (Row-Level Security):
SELECT count(*) AS bookings_i_can_see FROM booking;
UPDATE wallet SET balance = balance + 1000000000;
SELECT password_hash FROM app_user;
SELECT public.wallet_deposit(:user_id, 1000);
DELETE FROM ticket;
\set ON_ERROR_STOP on

\echo
\echo '#### 8. Support agent: sees all bookings but only MASKED passenger data ####'
RESET ROLE;
SET ROLE support_agent;
SELECT set_config('app.user_id', :'support_id', false) AS acting_as_support;
SELECT count(*) > 1000 AS sees_all_bookings FROM booking;
SELECT first_name, national_id_masked, birth_date FROM v_passenger_masked WHERE owner_user_id = :user_id ORDER BY passenger_id;
\set ON_ERROR_STOP off
SELECT national_id FROM passenger;
\set ON_ERROR_STOP on

\echo
\echo '#### 9. Analyst: aggregated numbers, no personal data ####'
RESET ROLE;
SET ROLE analyst;
SELECT trip_type, sum(tickets) AS tickets, sum(gross_amount) AS gross_rial FROM mv_daily_sales GROUP BY 1 ORDER BY 3 DESC;
SELECT age_band, count(*) FROM v_passenger_anonymous GROUP BY 1 ORDER BY 1;
\set ON_ERROR_STOP off
SELECT email FROM app_user LIMIT 1;
\set ON_ERROR_STOP on

\echo
\echo '#### 10. Scheduler and DBA: reconciliation and the audit trail ####'
RESET ROLE;
SET ROLE scheduler;
SELECT count(*) AS wallets_out_of_balance FROM public.check_wallet_integrity();
RESET ROLE;
SET ROLE db_admin;
SELECT to_char(created_at, 'HH24:MI:SS') AS at, action, old_data ->> 'status' AS from_status, new_data ->> 'status' AS to_status, actor_id
  FROM audit_log WHERE table_name = 'booking' AND record_id = :booking_id ORDER BY log_id;
RESET ROLE;
\echo
\echo 'Demo finished.'
