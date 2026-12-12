\set ON_ERROR_STOP on
\set VERBOSITY terse
SET client_min_messages = notice;
BEGIN;

CREATE FUNCTION pg_temp.ok(label TEXT, cond BOOLEAN) RETURNS void LANGUAGE plpgsql AS $$
BEGIN
    IF cond IS TRUE THEN RAISE NOTICE 'PASS  %', label; ELSE RAISE NOTICE 'FAIL  %', label; END IF;
END $$;

-- run a statement that MUST fail with a message containing pat
CREATE FUNCTION pg_temp.err(label TEXT, stmt TEXT, pat TEXT) RETURNS void LANGUAGE plpgsql AS $$
BEGIN
    EXECUTE stmt;
    RAISE NOTICE 'FAIL  % (no error was raised)', label;
EXCEPTION WHEN OTHERS THEN
    IF position(pat IN SQLERRM) > 0 THEN RAISE NOTICE 'PASS  %', label;
    ELSE RAISE NOTICE 'FAIL  %  -> got: %', label, SQLERRM; END IF;
END $$;

CREATE FUNCTION pg_temp.orphan_trip(p_vehicle BIGINT, p_route BIGINT) RETURNS void LANGUAGE plpgsql AS $$
BEGIN
    INSERT INTO trip (trip_type, vehicle_id, route_id, departure_time, arrival_time)
    VALUES ('flight', p_vehicle, p_route, now() + interval '9 days', now() + interval '9 days 1 hour');
    SET CONSTRAINTS ctrg_trip_subtype IMMEDIATE;      -- same check that runs at COMMIT
END $$;

DO $$
DECLARE
    c1 BIGINT; c2 BIGINT; s1 BIGINT; s2 BIGINT; prov BIGINT; veh1 BIGINT; veh2 BIGINT; rt BIGINT;
    trip1 BIGINT; trip2 BIGINT; dep TIMESTAMPTZ;
    u1 BIGINT; u2 BIGINT;
    p_adult BIGINT; p_child BIGINT; p_inf BIGINT; p_adult2 BIGINT; p_u2 BIGINT;
    b1 BIGINT; b2 BIGINT; b3 BIGINT; b_bulk BIGINT;
    pay1 BIGINT; pay2 BIGINT; refund1 BIGINT; tid BIGINT; v_seat TEXT; v_free BIGINT;
    v_bal NUMERIC; v_before NUMERIC; v_avail_before BIGINT; v_avail_after BIGINT; n INT; d NUMERIC; v_pre INT;
BEGIN
    -- ------------------------------------------------------------- setup
    INSERT INTO city (name_fa, province) VALUES ('ZZ-TestCity-A','ZZ-Test') RETURNING city_id INTO c1;
    INSERT INTO city (name_fa, province) VALUES ('ZZ-TestCity-B','ZZ-Test')  RETURNING city_id INTO c2;
    INSERT INTO station (city_id, station_type, name, code) VALUES (c1,'airport','Imam Khomeini','TIKA') RETURNING station_id INTO s1;
    INSERT INTO station (city_id, station_type, name, code) VALUES (c2,'airport','Shiraz Intl','TSYZ')   RETURNING station_id INTO s2;
    INSERT INTO provider (name, provider_type) VALUES ('TestAir','airline') RETURNING provider_id INTO prov;
    INSERT INTO vehicle (provider_id, vehicle_type, registration_code, capacity) VALUES (prov,'airplane','T-10',10) RETURNING vehicle_id INTO veh1;
    INSERT INTO vehicle (provider_id, vehicle_type, registration_code, capacity) VALUES (prov,'airplane','T-12',12) RETURNING vehicle_id INTO veh2;
    INSERT INTO route (origin_station_id, destination_station_id) VALUES (s1,s2) RETURNING route_id INTO rt;

    dep := now() + interval '5 days';
    INSERT INTO trip (trip_type, vehicle_id, route_id, departure_time, arrival_time)
    VALUES ('flight', veh1, rt, dep, dep + interval '2 hours') RETURNING trip_id INTO trip1;
    INSERT INTO flight_trip (trip_id, flight_number) VALUES (trip1, 'T100');
    INSERT INTO trip_seat (trip_id, seat_class_id, seat_number)
        SELECT trip1, 1, g || 'A' FROM generate_series(1,10) g;
    INSERT INTO trip_fare VALUES (trip1,1,'adult',1000000),(trip1,1,'child',750000),(trip1,1,'infant',100000);

    INSERT INTO trip (trip_type, vehicle_id, route_id, departure_time, arrival_time)
    VALUES ('flight', veh2, rt, dep + interval '1 day', dep + interval '1 day 2 hours') RETURNING trip_id INTO trip2;
    INSERT INTO flight_trip (trip_id, flight_number) VALUES (trip2, 'T200');
    INSERT INTO trip_seat (trip_id, seat_class_id, seat_number)
        SELECT trip2, 1, g || 'B' FROM generate_series(1,12) g;
    INSERT INTO trip_fare VALUES (trip2,1,'adult',500000);

    INSERT INTO app_user (email, phone, password_hash, first_name, last_name) VALUES ('u1@t.com','0911','h','U','One') RETURNING user_id INTO u1;
    INSERT INTO app_user (email, phone, password_hash, first_name, last_name) VALUES ('u2@t.com','0912','h','U','Two') RETURNING user_id INTO u2;

    INSERT INTO passenger (owner_user_id, first_name, last_name, national_id, birth_date, gender)
    VALUES (u1,'Ali','Adult','100','1990-01-01','male') RETURNING passenger_id INTO p_adult;
    INSERT INTO passenger (owner_user_id, first_name, last_name, national_id, birth_date, gender)
    VALUES (u1,'Sara','Child','101',(current_date - interval '8 years')::date,'female') RETURNING passenger_id INTO p_child;
    INSERT INTO passenger (owner_user_id, first_name, last_name, national_id, birth_date, gender)
    VALUES (u1,'Baby','Infant','102',(current_date - interval '1 year')::date,'male') RETURNING passenger_id INTO p_inf;
    INSERT INTO passenger (owner_user_id, first_name, last_name, national_id, birth_date, gender)
    VALUES (u1,'Reza','Adult2','103','1985-05-05','male') RETURNING passenger_id INTO p_adult2;
    INSERT INTO passenger (owner_user_id, first_name, last_name, national_id, birth_date, gender)
    VALUES (u2,'Mina','Two','200','1992-02-02','female') RETURNING passenger_id INTO p_u2;
    INSERT INTO passenger (owner_user_id, first_name, last_name, national_id, birth_date, gender)
        SELECT u1, 'B'||g, 'BULK', '9'||g, '1990-01-01', 'male' FROM generate_series(1,10) g;

    PERFORM pg_temp.ok('age boundaries: infant until the day BEFORE the 2nd birthday (regression)',
        passenger_category_at('2024-08-19','2026-08-18') = 'infant' AND passenger_category_at('2024-08-19','2026-08-19') = 'child'
        AND passenger_category_at('2014-08-19','2026-08-18') = 'child' AND passenger_category_at('2014-08-19','2026-08-19') = 'adult');

    PERFORM pg_temp.ok('new user automatically gets a wallet and the customer role',
        EXISTS (SELECT 1 FROM wallet WHERE user_id = u1)
        AND EXISTS (SELECT 1 FROM user_role ur JOIN role r USING (role_id) WHERE ur.user_id = u1 AND r.name = 'customer'));

    -- --------------------------------------------------- booking (BR1,2,5,7)
    b1 := create_booking(u1, trip1, jsonb_build_array(
            jsonb_build_object('passenger_id', p_adult, 'seat_class_id', 1),
            jsonb_build_object('passenger_id', p_child, 'seat_class_id', 1),
            jsonb_build_object('passenger_id', p_inf,   'seat_class_id', 1)));
    PERFORM pg_temp.ok('booking is pending with a 15-minute hold (BR2)',
        (SELECT status = 'pending' AND expires_at = now() + interval '15 minutes' FROM booking WHERE booking_id = b1));
    PERFORM pg_temp.ok('subtotal = 1,000,000 + 750,000 + 100,000 (fares by age category)',
        (SELECT subtotal = 1850000 AND total_amount = 1850000 FROM booking WHERE booking_id = b1));
    PERFORM pg_temp.ok('infant ticket has NO seat, adult and child have different seats (BR5)',
        (SELECT count(*) FILTER (WHERE passenger_category = 'infant' AND trip_seat_id IS NULL) = 1
            AND count(DISTINCT trip_seat_id) = 2 FROM ticket WHERE booking_id = b1));
    PERFORM pg_temp.ok('price_paid is frozen per ticket (BR7)',
        (SELECT price_paid FROM ticket WHERE booking_id = b1 AND passenger_category = 'child') = 750000);

    SELECT s.seat_number INTO v_seat FROM ticket t JOIN trip_seat s USING (trip_seat_id)
     WHERE t.booking_id = b1 AND t.passenger_category = 'adult';
    PERFORM pg_temp.err('taken seat cannot be booked again (BR1)',
        format('SELECT create_booking(%s,%s,%L::jsonb)', u1, trip1,
               jsonb_build_array(jsonb_build_object('passenger_id', p_adult2, 'seat_class_id', 1, 'seat_number', v_seat))),
        'SEAT_TAKEN');
    PERFORM pg_temp.err('cannot book with someone else''s saved passenger',
        format('SELECT create_booking(%s,%s,%L::jsonb)', u2, trip1,
               jsonb_build_array(jsonb_build_object('passenger_id', p_adult, 'seat_class_id', 1))),
        'PASSENGER_NOT_OWNED');
    PERFORM pg_temp.err('10 passengers in one booking is rejected (BR6, function)',
        format('SELECT create_booking(%s,%s,(SELECT jsonb_agg(jsonb_build_object(''passenger_id'',passenger_id,''seat_class_id'',1)) FROM passenger WHERE last_name=''BULK''))', u1, trip2),
        'BR6_MAX_PASSENGERS');

    b_bulk := create_booking(u1, trip2, (SELECT jsonb_agg(jsonb_build_object('passenger_id', passenger_id, 'seat_class_id', 1))
                 FROM (SELECT passenger_id FROM passenger WHERE last_name = 'BULK' ORDER BY passenger_id LIMIT 9) s));
    PERFORM pg_temp.ok('9 passengers are accepted', (SELECT count(*) FROM ticket WHERE booking_id = b_bulk) = 9);
    SELECT trip_seat_id INTO v_free FROM trip_seat ts
     WHERE trip_id = trip2 AND NOT EXISTS (SELECT 1 FROM ticket t WHERE t.trip_seat_id = ts.trip_seat_id AND t.status IN ('reserved','issued')) LIMIT 1;
    PERFORM pg_temp.err('10th ticket inserted directly is rejected by the trigger (BR6)',
        format('INSERT INTO ticket (booking_id,passenger_id,trip_id,trip_seat_id,seat_class_id,passenger_category,price_paid) SELECT %s,passenger_id,%s,%s,1,''adult'',500000 FROM passenger WHERE last_name=''BULK'' ORDER BY passenger_id DESC LIMIT 1',
               b_bulk, trip2, v_free),
        'BR6_MAX_PASSENGERS');

    -- ------------------------------------------------------------ coupon (BR8,9)
    INSERT INTO coupon (code, discount_type, discount_value, max_discount, min_purchase, valid_from, valid_to, per_user_limit)
    VALUES ('OFF10','percent',10,100000,500000, now() - interval '1 day', now() + interval '30 days', 1);
    INSERT INTO coupon (code, discount_type, discount_value, valid_from, valid_to)
    VALUES ('OLD','fixed',50000, now() - interval '10 days', now() - interval '5 days');

    d := apply_coupon(u1, b1, 'OFF10');
    PERFORM pg_temp.ok('10% of 1,850,000 = 185,000 is capped at max_discount 100,000', d = 100000);
    PERFORM pg_temp.ok('booking total updated to 1,750,000',
        (SELECT total_amount = 1750000 AND discount_amount = 100000 FROM booking WHERE booking_id = b1));
    PERFORM pg_temp.err('second coupon on the same booking is rejected',
        format('SELECT apply_coupon(%s,%s,%L)', u1, b1, 'OFF10'), 'COUPON_ALREADY_APPLIED');
    PERFORM pg_temp.err('same coupon twice by one user is rejected (BR9)',
        format('SELECT apply_coupon(%s,%s,%L)', u1, b_bulk, 'OFF10'), 'COUPON_USER_LIMIT');
    PERFORM pg_temp.err('expired coupon is rejected (BR8)',
        format('SELECT apply_coupon(%s,%s,%L)', u1, b_bulk, 'OLD'), 'COUPON_EXPIRED');

    -- -------------------------------------------------------- payment (BR10)
    PERFORM wallet_deposit(u1, 500000);
    pay1 := pay_booking(u1, b1, 500000);
    PERFORM pg_temp.ok('wallet pays 500,000, gateway gets the remaining 1,250,000',
        (SELECT amount = 1250000 AND method = 'gateway' AND status = 'initiated' FROM payment WHERE payment_id = pay1));
    PERFORM pg_temp.ok('wallet is now 0 and has 2 transactions (deposit, payment)',
        (SELECT balance = 0 FROM wallet WHERE user_id = u1)
        AND (SELECT count(*) FROM wallet_transaction wt JOIN wallet w USING (wallet_id) WHERE w.user_id = u1) = 2);
    PERFORM pg_temp.err('second payment while one is waiting is rejected',
        format('SELECT pay_booking(%s,%s,0)', u1, b1), 'PAYMENT_IN_PROGRESS');
    PERFORM pg_temp.ok('gateway success confirms the booking', confirm_gateway_payment(pay1, 'BANK-REF-1', TRUE));
    PERFORM pg_temp.ok('booking confirmed and all 3 tickets issued with numbers',
        (SELECT status = 'confirmed' FROM booking WHERE booking_id = b1)
        AND (SELECT count(*) FROM ticket WHERE booking_id = b1 AND status = 'issued' AND ticket_number IS NOT NULL) = 3);
    PERFORM pg_temp.ok('successful payments add up to the total',
        (SELECT sum(amount) FROM payment WHERE booking_id = b1 AND status = 'success') = 1750000);

    PERFORM pg_temp.err('wallet can never go negative (BR10)',
        format('SELECT wallet_apply(%s,''payment'',999999999)', u2), 'INSUFFICIENT_WALLET_BALANCE');

    -- ------------------------------------------------------------ search
    PERFORM pg_temp.ok('search_trips finds the flight with price and seats',
        EXISTS (SELECT 1 FROM search_trips(c1, c2, (dep AT TIME ZONE 'Asia/Tehran')::date)
                 WHERE trip_id = trip1 AND min_adult_price = 1000000 AND available_seats = 8));

    -- ------------------------------------------------------ cancel / refund (BR11,12)
    PERFORM pg_temp.ok('penalty is 10% at 100h', get_penalty_percent(trip1, dep - interval '100 hours') = 10);
    PERFORM pg_temp.ok('penalty is 30% at 48h',  get_penalty_percent(trip1, dep - interval '48 hours')  = 30);
    PERFORM pg_temp.ok('penalty is 50% at 10h',  get_penalty_percent(trip1, dep - interval '10 hours')  = 50);
    PERFORM pg_temp.err('no cancellation after departure',
        format('SELECT get_penalty_percent(%s, %L)', trip1, dep + interval '1 hour'), 'TRIP_DEPARTED');

    SELECT ticket_id INTO tid FROM ticket WHERE booking_id = b1 AND passenger_category = 'adult';
    SELECT COALESCE(sum(available_seats),0) INTO v_avail_before FROM v_trip_availability WHERE trip_id = trip1;
    PERFORM pg_temp.err('a stranger cannot cancel my ticket',
        format('SELECT cancel_ticket(%s,%s)', u2, tid), 'FORBIDDEN');
    refund1 := cancel_ticket(u1, tid);
    -- share = round(1,000,000 x 1,750,000 / 1,850,000) = 945,946 ; x 90% -> floor = 851,351
    PERFORM pg_temp.ok('refund = paid share minus 10% penalty = 851,351 (coupon discount shared proportionally)',
        (SELECT refund_amount = 851351 AND penalty_percent = 10 AND status = 'completed' FROM refund WHERE refund_id = refund1));
    PERFORM pg_temp.ok('refund landed in the wallet', (SELECT balance = 851351 FROM wallet WHERE user_id = u1));
    PERFORM pg_temp.ok('ticket is refunded, booking stays confirmed (2 tickets remain)',
        (SELECT status = 'refunded' FROM ticket WHERE ticket_id = tid)
        AND (SELECT status = 'confirmed' FROM booking WHERE booking_id = b1));
    SELECT COALESCE(sum(available_seats),0) INTO v_avail_after FROM v_trip_availability WHERE trip_id = trip1;
    PERFORM pg_temp.ok('seat was released automatically (no status column to update)', v_avail_after = v_avail_before + 1);
    PERFORM pg_temp.err('cancelling twice is rejected',
        format('SELECT cancel_ticket(%s,%s)', u1, tid), 'TICKET_NOT_CANCELLABLE');

    -- ----------------------------------------------------- expiry (BR2)
    PERFORM wallet_deposit(u2, 300000);
    SELECT balance INTO v_before FROM wallet WHERE user_id = u2;
    b2 := create_booking(u2, trip1, jsonb_build_array(jsonb_build_object('passenger_id', p_u2, 'seat_class_id', 1)));
    pay2 := pay_booking(u2, b2, 300000);                       -- wallet part paid, gateway part waiting
    UPDATE booking SET expires_at = now() - interval '1 minute' WHERE booking_id = b2;
    -- the database may already contain old pending bookings, so compare with what is expirable right now
    SELECT count(*) INTO v_pre FROM booking WHERE status = 'pending' AND expires_at <= now();
    n := expire_pending_bookings();
    PERFORM pg_temp.ok('expire_pending_bookings handled every expired booking, including ours', n = v_pre AND v_pre >= 1);
    PERFORM pg_temp.ok('expired booking: tickets cancelled, gateway payment failed',
        (SELECT status = 'expired' FROM booking WHERE booking_id = b2)
        AND (SELECT status = 'cancelled' FROM ticket WHERE booking_id = b2)
        AND (SELECT status = 'failed' FROM payment WHERE payment_id = pay2));
    PERFORM pg_temp.ok('wallet part was returned to the wallet', (SELECT balance = v_before FROM wallet WHERE user_id = u2));
    PERFORM pg_temp.err('paying an expired booking is rejected',
        format('SELECT pay_booking(%s,%s,0)', u2, b2), 'BOOKING_EXPIRED');

    -- late gateway callback: money must not be lost
    b3 := create_booking(u2, trip1, jsonb_build_array(jsonb_build_object('passenger_id', p_u2, 'seat_class_id', 1)));
    pay2 := pay_booking(u2, b3, 0);
    UPDATE booking SET expires_at = now() - interval '1 minute' WHERE booking_id = b3;
    PERFORM pg_temp.ok('late gateway callback does not confirm an expired booking', NOT confirm_gateway_payment(pay2, 'LATE', TRUE));
    PERFORM pg_temp.ok('...and the paid money is credited to the wallet',
        (SELECT balance = v_before + 1000000 FROM wallet WHERE user_id = u2)
        AND (SELECT status = 'expired' FROM booking WHERE booking_id = b3));

    -- ------------------------------------------------ review (BR13), BR3
    PERFORM pg_temp.err('review before the trip is completed is rejected (BR13)',
        format('INSERT INTO review (booking_id,user_id,rating) VALUES (%s,%s,5)', b1, u1), 'BR13_NOT_COMPLETED');
    UPDATE trip SET departure_time = now() - interval '2 days',
                    arrival_time   = now() - interval '2 days' + interval '2 hours' WHERE trip_id = trip1;
    INSERT INTO review (booking_id, user_id, rating, comment) VALUES (b1, u1, 5, 'great');
    PERFORM pg_temp.ok('review accepted after the trip was made', EXISTS (SELECT 1 FROM review WHERE booking_id = b1));
    PERFORM pg_temp.err('second review for the same booking is rejected (BR13)',
        format('INSERT INTO review (booking_id,user_id,rating) VALUES (%s,%s,4)', b1, u1), 'duplicate key');
    DELETE FROM review WHERE booking_id = b1;      -- so only the FK can reject the next insert
    PERFORM pg_temp.err('someone else cannot review my booking (composite FK)',
        format('INSERT INTO review (booking_id,user_id,rating) VALUES (%s,%s,4)', b1, u2), 'foreign key');
    PERFORM pg_temp.err('booking a departed trip is rejected (BR3)',
        format('SELECT create_booking(%s,%s,%L::jsonb)', u1, trip1,
               jsonb_build_array(jsonb_build_object('passenger_id', p_adult2, 'seat_class_id', 1))),
        'TRIP_NOT_BOOKABLE');
    SELECT trip_seat_id INTO v_free FROM trip_seat WHERE trip_id = trip1 ORDER BY trip_seat_id DESC LIMIT 1;
    PERFORM pg_temp.err('inserting a ticket directly for a departed trip is rejected by the trigger (BR3)',
        format('INSERT INTO ticket (booking_id,passenger_id,trip_id,trip_seat_id,seat_class_id,passenger_category,price_paid) VALUES (%s,%s,%s,%s,1,''adult'',1)',
               b_bulk, p_adult2, trip1, v_free),
        'TRIP_NOT_BOOKABLE');

    -- ----------------------------------------------------- structure rules
    PERFORM pg_temp.err('11th seat on a 10-seat vehicle is rejected (BR4)',
        format('INSERT INTO trip_seat (trip_id,seat_class_id,seat_number) VALUES (%s,1,''99Z'')', trip1),
        'CAPACITY_EXCEEDED');
    PERFORM pg_temp.err('a trip without a subtype row is rejected at commit (total generalization)',
        format('SELECT pg_temp.orphan_trip(%s,%s)', veh1, rt), 'TOTAL_GENERALIZATION');
    PERFORM pg_temp.ok('audit_log recorded booking changes',
        (SELECT count(*) FROM audit_log WHERE table_name = 'booking') > 0);
    PERFORM pg_temp.ok('audit_log never contains password_hash',
        NOT EXISTS (SELECT 1 FROM audit_log WHERE new_data ? 'password_hash' OR old_data ? 'password_hash'));
END $$;

ROLLBACK;
