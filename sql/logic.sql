BEGIN;

-- =====================================================================
-- 1. TRIGGERS ON DATA RULES
-- =====================================================================

-- ---- New user -> wallet + 'customer' role --------------------------
CREATE OR REPLACE FUNCTION trg_user_defaults() RETURNS trigger AS $$
BEGIN
    INSERT INTO wallet (user_id) VALUES (NEW.user_id);
    INSERT INTO user_role (user_id, role_id)
        SELECT NEW.user_id, role_id FROM role WHERE name = 'customer';
    RETURN NEW;
END $$ LANGUAGE plpgsql;

DROP TRIGGER IF EXISTS trg_app_user_defaults ON app_user;
CREATE TRIGGER trg_app_user_defaults AFTER INSERT ON app_user
    FOR EACH ROW EXECUTE FUNCTION trg_user_defaults();

-- ---- BR4: number of seats must not exceed vehicle capacity ----------
CREATE OR REPLACE FUNCTION trg_trip_seat_capacity() RETURNS trigger AS $$
DECLARE v_cap INT; v_cnt INT;
BEGIN
    -- lock the trip row so concurrent seat inserts are serialized
    SELECT v.capacity INTO v_cap
      FROM trip t JOIN vehicle v ON v.vehicle_id = t.vehicle_id
     WHERE t.trip_id = NEW.trip_id
       FOR NO KEY UPDATE OF t;
    SELECT count(*) INTO v_cnt FROM trip_seat WHERE trip_id = NEW.trip_id;
    IF v_cnt >= v_cap THEN
        RAISE EXCEPTION 'CAPACITY_EXCEEDED: trip % already has % seats (capacity %)',
            NEW.trip_id, v_cnt, v_cap;
    END IF;
    RETURN NEW;
END $$ LANGUAGE plpgsql;

DROP TRIGGER IF EXISTS trg_trip_seat_capacity ON trip_seat;
CREATE TRIGGER trg_trip_seat_capacity BEFORE INSERT ON trip_seat
    FOR EACH ROW EXECUTE FUNCTION trg_trip_seat_capacity();

-- ---- BR3, BR6 + consistency checks on new tickets ------------------
CREATE OR REPLACE FUNCTION trg_ticket_rules() RETURNS trigger AS $$
DECLARE
    v_trip   trip%ROWTYPE;
    v_class  seat_class%ROWTYPE;
    v_seat_class BIGINT;
    v_cnt    INT;
BEGIN
    -- BR3: trip must be scheduled and in the future
    SELECT * INTO v_trip FROM trip WHERE trip_id = NEW.trip_id;
    IF v_trip.status <> 'scheduled' OR v_trip.departure_time <= now() THEN
        RAISE EXCEPTION 'TRIP_NOT_BOOKABLE: trip % is not open for booking', NEW.trip_id;
    END IF;

    -- seat class must belong to this kind of trip
    SELECT * INTO v_class FROM seat_class WHERE seat_class_id = NEW.seat_class_id;
    IF v_class.trip_type <> v_trip.trip_type THEN
        RAISE EXCEPTION 'CLASS_MISMATCH: seat class % is not valid for a % trip',
            NEW.seat_class_id, v_trip.trip_type;
    END IF;

    -- the physical seat must be of the same class as the ticket
    IF NEW.trip_seat_id IS NOT NULL THEN
        SELECT seat_class_id INTO v_seat_class FROM trip_seat WHERE trip_seat_id = NEW.trip_seat_id;
        IF v_seat_class <> NEW.seat_class_id THEN
            RAISE EXCEPTION 'CLASS_MISMATCH: seat % has a different class than the ticket',
                NEW.trip_seat_id;
        END IF;
    END IF;

    -- BR6: at most 9 passengers per booking (lock booking to serialize)
    PERFORM 1 FROM booking WHERE booking_id = NEW.booking_id FOR NO KEY UPDATE;
    SELECT count(*) INTO v_cnt FROM ticket
     WHERE booking_id = NEW.booking_id AND status NOT IN ('cancelled','refunded');
    IF v_cnt >= 9 THEN
        RAISE EXCEPTION 'BR6_MAX_PASSENGERS: a booking cannot have more than 9 passengers';
    END IF;
    RETURN NEW;
END $$ LANGUAGE plpgsql;

DROP TRIGGER IF EXISTS trg_ticket_rules ON ticket;
CREATE TRIGGER trg_ticket_rules BEFORE INSERT ON ticket
    FOR EACH ROW EXECUTE FUNCTION trg_ticket_rules();

-- ---- BR13: review only after a trip was actually made --------------
CREATE OR REPLACE FUNCTION trg_review_rules() RETURNS trigger AS $$
BEGIN
    IF NOT EXISTS (
        SELECT 1
          FROM booking b
          JOIN ticket  t  ON t.booking_id = b.booking_id AND t.status = 'issued'
          JOIN trip    tr ON tr.trip_id = t.trip_id
         WHERE b.booking_id = NEW.booking_id
           AND b.status = 'confirmed'
           AND tr.status <> 'cancelled'
           AND tr.arrival_time <= now()
    ) THEN
        RAISE EXCEPTION 'BR13_NOT_COMPLETED: reviews are allowed only after the trip is completed';
    END IF;
    RETURN NEW;
END $$ LANGUAGE plpgsql;

DROP TRIGGER IF EXISTS trg_review_rules ON review;
CREATE TRIGGER trg_review_rules BEFORE INSERT ON review
    FOR EACH ROW EXECUTE FUNCTION trg_review_rules();

-- ---- Generalization is TOTAL: every trip must have its subtype row --
-- Deferred: checked at COMMIT so trip and subtype can be inserted in
-- the same transaction in any order.
CREATE OR REPLACE FUNCTION trg_trip_subtype_check() RETURNS trigger AS $$
DECLARE v_id BIGINT; v_type TEXT; v_ok BOOLEAN;
BEGIN
    v_id := CASE WHEN TG_OP = 'DELETE' THEN OLD.trip_id ELSE NEW.trip_id END;
    SELECT trip_type INTO v_type FROM trip WHERE trip_id = v_id;
    IF v_type IS NULL THEN RETURN NULL; END IF;       -- trip itself was deleted
    v_ok := CASE v_type
        WHEN 'flight' THEN EXISTS (SELECT 1 FROM flight_trip WHERE trip_id = v_id)
        WHEN 'train'  THEN EXISTS (SELECT 1 FROM train_trip  WHERE trip_id = v_id)
        WHEN 'bus'    THEN EXISTS (SELECT 1 FROM bus_trip    WHERE trip_id = v_id)
    END;
    IF NOT v_ok THEN
        RAISE EXCEPTION 'TOTAL_GENERALIZATION: trip % (%) has no matching subtype row', v_id, v_type;
    END IF;
    RETURN NULL;
END $$ LANGUAGE plpgsql;

DROP TRIGGER IF EXISTS ctrg_trip_subtype ON trip;
CREATE CONSTRAINT TRIGGER ctrg_trip_subtype AFTER INSERT OR UPDATE OF trip_type ON trip
    DEFERRABLE INITIALLY DEFERRED FOR EACH ROW EXECUTE FUNCTION trg_trip_subtype_check();
DROP TRIGGER IF EXISTS ctrg_flight_subtype ON flight_trip;
CREATE CONSTRAINT TRIGGER ctrg_flight_subtype AFTER DELETE ON flight_trip
    DEFERRABLE INITIALLY DEFERRED FOR EACH ROW EXECUTE FUNCTION trg_trip_subtype_check();
DROP TRIGGER IF EXISTS ctrg_train_subtype ON train_trip;
CREATE CONSTRAINT TRIGGER ctrg_train_subtype AFTER DELETE ON train_trip
    DEFERRABLE INITIALLY DEFERRED FOR EACH ROW EXECUTE FUNCTION trg_trip_subtype_check();
DROP TRIGGER IF EXISTS ctrg_bus_subtype ON bus_trip;
CREATE CONSTRAINT TRIGGER ctrg_bus_subtype AFTER DELETE ON bus_trip
    DEFERRABLE INITIALLY DEFERRED FOR EACH ROW EXECUTE FUNCTION trg_trip_subtype_check();

-- ---- Generic audit trigger -----------------------------------------
-- Usage: EXECUTE FUNCTION audit_row('<pk column>')
-- The application sets the actor with:  SET LOCAL app.user_id = '42';
CREATE OR REPLACE FUNCTION audit_row() RETURNS trigger AS $$
DECLARE v_old JSONB; v_new JSONB; v_id BIGINT;
BEGIN
    IF TG_OP IN ('UPDATE','DELETE') THEN v_old := to_jsonb(OLD) - 'password_hash'; END IF;
    IF TG_OP IN ('INSERT','UPDATE') THEN v_new := to_jsonb(NEW) - 'password_hash'; END IF;
    IF TG_OP = 'UPDATE' AND v_old = v_new THEN RETURN NULL; END IF;
    v_id := (COALESCE(v_new, v_old) ->> TG_ARGV[0])::BIGINT;
    INSERT INTO audit_log (table_name, record_id, action, old_data, new_data, actor_id)
    VALUES (TG_TABLE_NAME, v_id, TG_OP, v_old, v_new,
            NULLIF(current_setting('app.user_id', true), '')::BIGINT);
    RETURN NULL;
END $$ LANGUAGE plpgsql;

DROP TRIGGER IF EXISTS trg_audit_app_user ON app_user;
CREATE TRIGGER trg_audit_app_user  AFTER INSERT OR UPDATE OR DELETE ON app_user
    FOR EACH ROW EXECUTE FUNCTION audit_row('user_id');
DROP TRIGGER IF EXISTS trg_audit_booking ON booking;
CREATE TRIGGER trg_audit_booking   AFTER INSERT OR UPDATE OR DELETE ON booking
    FOR EACH ROW EXECUTE FUNCTION audit_row('booking_id');
DROP TRIGGER IF EXISTS trg_audit_ticket ON ticket;
CREATE TRIGGER trg_audit_ticket    AFTER INSERT OR UPDATE OR DELETE ON ticket
    FOR EACH ROW EXECUTE FUNCTION audit_row('ticket_id');
DROP TRIGGER IF EXISTS trg_audit_payment ON payment;
CREATE TRIGGER trg_audit_payment   AFTER INSERT OR UPDATE OR DELETE ON payment
    FOR EACH ROW EXECUTE FUNCTION audit_row('payment_id');
DROP TRIGGER IF EXISTS trg_audit_wallet ON wallet;
CREATE TRIGGER trg_audit_wallet    AFTER UPDATE ON wallet
    FOR EACH ROW EXECUTE FUNCTION audit_row('wallet_id');
DROP TRIGGER IF EXISTS trg_audit_refund ON refund;
CREATE TRIGGER trg_audit_refund    AFTER INSERT OR UPDATE OR DELETE ON refund
    FOR EACH ROW EXECUTE FUNCTION audit_row('refund_id');
DROP TRIGGER IF EXISTS trg_audit_coupon ON coupon;
CREATE TRIGGER trg_audit_coupon    AFTER INSERT OR UPDATE OR DELETE ON coupon
    FOR EACH ROW EXECUTE FUNCTION audit_row('coupon_id');
DROP TRIGGER IF EXISTS trg_audit_trip ON trip;
CREATE TRIGGER trg_audit_trip      AFTER INSERT OR UPDATE OR DELETE ON trip
    FOR EACH ROW EXECUTE FUNCTION audit_row('trip_id');

-- =====================================================================
-- 2. HELPER FUNCTIONS
-- =====================================================================

-- Passenger category by age on the travel date (BR5)
--   < 2 years: infant | 2..11: child | 12+: adult
CREATE OR REPLACE FUNCTION passenger_category_at(p_birth DATE, p_on DATE)
RETURNS TEXT LANGUAGE sql IMMUTABLE AS $$
    -- NOTE: do NOT compare age() with interval '2 years': PostgreSQL treats a
    -- month as 30 days when comparing intervals, so '1 year 11 mons 30 days'
    -- would equal '2 years'. date_part('year', age()) gives COMPLETED years.
    SELECT CASE
        WHEN date_part('year', age(p_on, p_birth)) < 2  THEN 'infant'
        WHEN date_part('year', age(p_on, p_birth)) < 12 THEN 'child'
        ELSE 'adult' END
$$;

-- BR11: cancellation penalty by hours left until departure
CREATE OR REPLACE FUNCTION get_penalty_percent(p_trip_id BIGINT, p_at TIMESTAMPTZ DEFAULT now())
RETURNS INT LANGUAGE plpgsql STABLE AS $$
DECLARE v_dep TIMESTAMPTZ; v_type TEXT; v_hours NUMERIC; v_pen INT;
BEGIN
    SELECT departure_time, trip_type INTO v_dep, v_type FROM trip WHERE trip_id = p_trip_id;
    IF NOT FOUND THEN RAISE EXCEPTION 'TRIP_NOT_FOUND: %', p_trip_id; END IF;
    v_hours := extract(epoch FROM (v_dep - p_at)) / 3600.0;
    IF v_hours <= 0 THEN
        RAISE EXCEPTION 'TRIP_DEPARTED: cancellation is not possible after departure';
    END IF;
    SELECT penalty_percent INTO v_pen
      FROM cancellation_policy
     WHERE trip_type = v_type
       AND v_hours >= min_hours_before
       AND (max_hours_before IS NULL OR v_hours < max_hours_before);
    IF v_pen IS NULL THEN
        RAISE EXCEPTION 'NO_POLICY: no cancellation policy covers % hours for %', v_hours, v_type;
    END IF;
    RETURN v_pen;
END $$;

-- Wallet movement (the ONLY place that changes wallet.balance)
--   'payment' subtracts, 'deposit' and 'refund' add.
CREATE OR REPLACE FUNCTION wallet_apply(
    p_user_id BIGINT, p_type TEXT, p_amount NUMERIC,
    p_payment_id BIGINT DEFAULT NULL, p_refund_id BIGINT DEFAULT NULL)
RETURNS NUMERIC LANGUAGE plpgsql AS $$
DECLARE v_wallet BIGINT; v_bal NUMERIC; v_new NUMERIC;
BEGIN
    IF p_amount <= 0 THEN RAISE EXCEPTION 'BAD_AMOUNT: amount must be positive'; END IF;
    SELECT wallet_id, balance INTO v_wallet, v_bal FROM wallet WHERE user_id = p_user_id FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'WALLET_NOT_FOUND: user %', p_user_id; END IF;
    v_new := CASE WHEN p_type = 'payment' THEN v_bal - p_amount ELSE v_bal + p_amount END;
    IF v_new < 0 THEN
        RAISE EXCEPTION 'INSUFFICIENT_WALLET_BALANCE: balance % is less than %', v_bal, p_amount;
    END IF;
    -- security.sql installs a guard trigger: balance may only change while this
    -- transaction-local flag is on, i.e. only through this function
    PERFORM set_config('app.wallet_op', 'on', true);
    UPDATE wallet SET balance = v_new WHERE wallet_id = v_wallet;
    PERFORM set_config('app.wallet_op', 'off', true);
    INSERT INTO wallet_transaction (wallet_id, tx_type, amount, balance_after,
                                    related_payment_id, related_refund_id)
    VALUES (v_wallet, p_type, p_amount, v_new, p_payment_id, p_refund_id);
    RETURN v_new;
END $$;

CREATE OR REPLACE FUNCTION wallet_deposit(p_user_id BIGINT, p_amount NUMERIC)
RETURNS NUMERIC LANGUAGE sql AS $$ SELECT wallet_apply(p_user_id, 'deposit', p_amount) $$;

-- =====================================================================
-- 3. BOOKING (BR1, BR2, BR3, BR5, BR6, BR7)
--    p_items: [{"passenger_id":1,"seat_class_id":1,"seat_number":"1A"}, ...]
--    seat_number is optional: omitted -> the system picks a free seat.
--    The passenger category is derived from birth date, never trusted
--    from the client.
-- =====================================================================
CREATE OR REPLACE FUNCTION create_booking(p_user_id BIGINT, p_trip_id BIGINT, p_items JSONB)
RETURNS BIGINT LANGUAGE plpgsql AS $$
DECLARE
    v_trip trip%ROWTYPE;
    v_booking BIGINT;
    v_item RECORD;
    v_birth DATE; v_cat TEXT; v_price NUMERIC; v_seat BIGINT;
    v_subtotal NUMERIC := 0;
BEGIN
    IF NOT EXISTS (SELECT 1 FROM app_user WHERE user_id = p_user_id AND status = 'active') THEN
        RAISE EXCEPTION 'USER_NOT_ACTIVE: user %', p_user_id;
    END IF;
    IF p_items IS NULL OR jsonb_typeof(p_items) <> 'array'
       OR jsonb_array_length(p_items) NOT BETWEEN 1 AND 9 THEN
        RAISE EXCEPTION 'BR6_MAX_PASSENGERS: a booking needs 1 to 9 passengers';
    END IF;

    SELECT * INTO v_trip FROM trip WHERE trip_id = p_trip_id;
    IF NOT FOUND THEN RAISE EXCEPTION 'TRIP_NOT_FOUND: %', p_trip_id; END IF;
    IF v_trip.status <> 'scheduled' OR v_trip.departure_time <= now() THEN
        RAISE EXCEPTION 'TRIP_NOT_BOOKABLE: trip % is not open for booking', p_trip_id;
    END IF;

    INSERT INTO booking (user_id, status, expires_at, subtotal, total_amount)
    VALUES (p_user_id, 'pending', now() + interval '15 minutes', 0, 0)       -- BR2
    RETURNING booking_id INTO v_booking;

    FOR v_item IN
        SELECT * FROM jsonb_to_recordset(p_items)
            AS x(passenger_id BIGINT, seat_class_id BIGINT, seat_number TEXT)
    LOOP
        SELECT birth_date INTO v_birth FROM passenger
         WHERE passenger_id = v_item.passenger_id AND owner_user_id = p_user_id;
        IF NOT FOUND THEN
            RAISE EXCEPTION 'PASSENGER_NOT_OWNED: passenger % is not in your list', v_item.passenger_id;
        END IF;

        v_cat := passenger_category_at(v_birth, (v_trip.departure_time AT TIME ZONE 'Asia/Tehran')::date);

        SELECT price INTO v_price FROM trip_fare
         WHERE trip_id = p_trip_id AND seat_class_id = v_item.seat_class_id AND passenger_category = v_cat;
        IF NOT FOUND THEN
            RAISE EXCEPTION 'FARE_NOT_FOUND: no % fare for class % on trip %',
                v_cat, v_item.seat_class_id, p_trip_id;
        END IF;

        v_seat := NULL;
        IF v_cat <> 'infant' THEN                        -- BR5: infants have no seat
            IF v_item.seat_number IS NOT NULL THEN
                -- specific seat: lock it, then re-check (fresh snapshot per statement)
                SELECT trip_seat_id INTO v_seat FROM trip_seat
                 WHERE trip_id = p_trip_id AND seat_number = v_item.seat_number
                   AND seat_class_id = v_item.seat_class_id
                   FOR UPDATE;
                IF NOT FOUND THEN
                    RAISE EXCEPTION 'SEAT_NOT_FOUND: seat % in class %', v_item.seat_number, v_item.seat_class_id;
                END IF;
                IF EXISTS (SELECT 1 FROM ticket WHERE trip_seat_id = v_seat
                              AND status IN ('reserved','issued')) THEN
                    RAISE EXCEPTION 'SEAT_TAKEN: seat % is no longer available', v_item.seat_number;  -- BR1
                END IF;
            ELSE
                -- automatic: first free seat that nobody else is working on
                LOOP
                    SELECT ts.trip_seat_id INTO v_seat FROM trip_seat ts
                     WHERE ts.trip_id = p_trip_id AND ts.seat_class_id = v_item.seat_class_id
                       AND NOT EXISTS (SELECT 1 FROM ticket t WHERE t.trip_seat_id = ts.trip_seat_id
                                          AND t.status IN ('reserved','issued'))
                     ORDER BY ts.trip_seat_id
                     LIMIT 1
                       FOR UPDATE OF ts SKIP LOCKED;
                    IF NOT FOUND THEN
                        RAISE EXCEPTION 'NO_SEAT_AVAILABLE: class % on trip %', v_item.seat_class_id, p_trip_id;
                    END IF;
                    -- another session may have committed a ticket just before we locked
                    EXIT WHEN NOT EXISTS (SELECT 1 FROM ticket WHERE trip_seat_id = v_seat
                                             AND status IN ('reserved','issued'));
                END LOOP;
            END IF;
        END IF;

        INSERT INTO ticket (booking_id, passenger_id, trip_id, trip_seat_id, seat_class_id,
                            passenger_category, price_paid, status)
        VALUES (v_booking, v_item.passenger_id, p_trip_id, v_seat, v_item.seat_class_id,
                v_cat, v_price, 'reserved');                                   -- BR7: price frozen
        v_subtotal := v_subtotal + v_price;
    END LOOP;

    UPDATE booking SET subtotal = v_subtotal, total_amount = v_subtotal WHERE booking_id = v_booking;
    RETURN v_booking;
END $$;

-- =====================================================================
-- 4. COUPON (BR8, BR9)
-- =====================================================================
CREATE OR REPLACE FUNCTION apply_coupon(p_user_id BIGINT, p_booking_id BIGINT, p_code TEXT)
RETURNS NUMERIC LANGUAGE plpgsql AS $$
DECLARE
    v_b booking%ROWTYPE; v_c coupon%ROWTYPE;
    v_total_uses INT; v_user_uses INT; v_disc NUMERIC;
BEGIN
    SELECT * INTO v_b FROM booking WHERE booking_id = p_booking_id FOR UPDATE;
    IF NOT FOUND OR v_b.user_id <> p_user_id THEN
        RAISE EXCEPTION 'BOOKING_NOT_FOUND: %', p_booking_id;
    END IF;
    IF v_b.status <> 'pending' OR v_b.expires_at <= now() THEN
        RAISE EXCEPTION 'BOOKING_NOT_PENDING: coupon can only be applied to a live pending booking';
    END IF;
    IF EXISTS (SELECT 1 FROM coupon_usage WHERE booking_id = p_booking_id) THEN
        RAISE EXCEPTION 'COUPON_ALREADY_APPLIED: one coupon per booking';
    END IF;
    IF EXISTS (SELECT 1 FROM payment WHERE booking_id = p_booking_id) THEN
        RAISE EXCEPTION 'COUPON_AFTER_PAYMENT: apply the coupon before paying';
    END IF;

    SELECT * INTO v_c FROM coupon WHERE code = p_code FOR UPDATE;   -- serializes usage counting
    IF NOT FOUND OR NOT v_c.is_active THEN RAISE EXCEPTION 'COUPON_INVALID: %', p_code; END IF;
    IF now() < v_c.valid_from OR now() > v_c.valid_to THEN
        RAISE EXCEPTION 'COUPON_EXPIRED: % is outside its validity period', p_code;
    END IF;
    IF v_b.subtotal < v_c.min_purchase THEN
        RAISE EXCEPTION 'COUPON_MIN_PURCHASE: minimum purchase is %', v_c.min_purchase;
    END IF;

    -- usage of cancelled/expired bookings does not count
    SELECT count(*), count(*) FILTER (WHERE cu.user_id = p_user_id)
      INTO v_total_uses, v_user_uses
      FROM coupon_usage cu JOIN booking b ON b.booking_id = cu.booking_id
     WHERE cu.coupon_id = v_c.coupon_id AND b.status IN ('pending','confirmed');
    IF v_c.max_total_uses IS NOT NULL AND v_total_uses >= v_c.max_total_uses THEN
        RAISE EXCEPTION 'COUPON_EXHAUSTED: % has reached its usage limit', p_code;
    END IF;
    IF v_user_uses >= v_c.per_user_limit THEN
        RAISE EXCEPTION 'COUPON_USER_LIMIT: you have already used %', p_code;     -- BR9
    END IF;

    v_disc := CASE v_c.discount_type
        WHEN 'percent' THEN floor(v_b.subtotal * v_c.discount_value / 100)
        ELSE v_c.discount_value END;
    IF v_c.max_discount IS NOT NULL THEN v_disc := LEAST(v_disc, v_c.max_discount); END IF;
    v_disc := LEAST(v_disc, v_b.subtotal);

    INSERT INTO coupon_usage (coupon_id, user_id, booking_id) VALUES (v_c.coupon_id, p_user_id, p_booking_id);
    UPDATE booking SET discount_amount = v_disc, total_amount = subtotal - v_disc
     WHERE booking_id = p_booking_id;
    RETURN v_disc;
END $$;

-- =====================================================================
-- 5. PAYMENT AND TICKET ISSUING
-- =====================================================================

-- Internal: confirm booking and issue tickets (booking row must be locked)
CREATE OR REPLACE FUNCTION finalize_booking(p_booking_id BIGINT) RETURNS void
LANGUAGE plpgsql AS $$
BEGIN
    UPDATE ticket
       SET status = 'issued', ticket_number = 'TK' || lpad(ticket_id::text, 10, '0')
     WHERE booking_id = p_booking_id AND status = 'reserved';
    UPDATE booking SET status = 'confirmed', expires_at = NULL WHERE booking_id = p_booking_id;
END $$;

-- Internal: cancel a PENDING booking (expiry or user cancel), free its seats
-- and return any money already collected to the user's wallet.
CREATE OR REPLACE FUNCTION release_booking(p_booking_id BIGINT, p_new_status TEXT)
RETURNS void LANGUAGE plpgsql AS $$
DECLARE v_b booking%ROWTYPE; v_p RECORD;
BEGIN
    SELECT * INTO v_b FROM booking WHERE booking_id = p_booking_id FOR UPDATE;
    IF NOT FOUND OR v_b.status <> 'pending' THEN RETURN; END IF;   -- idempotent: no double refund
    UPDATE ticket  SET status = 'cancelled' WHERE booking_id = p_booking_id AND status = 'reserved';
    UPDATE payment SET status = 'failed'    WHERE booking_id = p_booking_id AND status = 'initiated';
    FOR v_p IN SELECT payment_id, amount FROM payment
                WHERE booking_id = p_booking_id AND status = 'success' LOOP
        PERFORM wallet_apply(v_b.user_id, 'refund', v_p.amount, v_p.payment_id, NULL);
    END LOOP;
    UPDATE booking SET status = p_new_status WHERE booking_id = p_booking_id;
END $$;

-- Pay (fully or partly) from the wallet. Whatever remains is sent to the
-- bank gateway: returns that payment_id, or NULL if the wallet covered all.
CREATE OR REPLACE FUNCTION pay_booking(p_user_id BIGINT, p_booking_id BIGINT, p_wallet_amount NUMERIC DEFAULT 0)
RETURNS BIGINT LANGUAGE plpgsql AS $$
DECLARE
    v_b booking%ROWTYPE; v_paid NUMERIC; v_remaining NUMERIC; v_gateway NUMERIC; v_pay BIGINT;
BEGIN
    SELECT * INTO v_b FROM booking WHERE booking_id = p_booking_id FOR UPDATE;
    IF NOT FOUND OR v_b.user_id <> p_user_id THEN
        RAISE EXCEPTION 'BOOKING_NOT_FOUND: %', p_booking_id;
    END IF;
    IF v_b.status <> 'pending' OR v_b.expires_at <= now() THEN
        RAISE EXCEPTION 'BOOKING_EXPIRED: the reservation is no longer valid';          -- BR2
    END IF;
    IF EXISTS (SELECT 1 FROM payment WHERE booking_id = p_booking_id AND status = 'initiated') THEN
        RAISE EXCEPTION 'PAYMENT_IN_PROGRESS: a gateway payment is already waiting for confirmation';
    END IF;

    SELECT COALESCE(sum(amount), 0) INTO v_paid FROM payment
     WHERE booking_id = p_booking_id AND status = 'success';
    v_remaining := v_b.total_amount - v_paid;
    IF p_wallet_amount < 0 OR p_wallet_amount > v_remaining THEN
        RAISE EXCEPTION 'BAD_AMOUNT: wallet amount must be between 0 and %', v_remaining;
    END IF;

    IF p_wallet_amount > 0 THEN
        INSERT INTO payment (booking_id, method, amount, status, paid_at)
        VALUES (p_booking_id, 'wallet', p_wallet_amount, 'success', now())
        RETURNING payment_id INTO v_pay;
        PERFORM wallet_apply(p_user_id, 'payment', p_wallet_amount, v_pay, NULL);      -- BR10 inside
    END IF;

    v_gateway := v_remaining - p_wallet_amount;
    IF v_gateway = 0 THEN
        PERFORM finalize_booking(p_booking_id);
        RETURN NULL;
    END IF;
    INSERT INTO payment (booking_id, method, amount, status)
    VALUES (p_booking_id, 'gateway', v_gateway, 'initiated')
    RETURNING payment_id INTO v_pay;
    RETURN v_pay;
END $$;

-- Called when the bank gateway reports back. Returns TRUE if the booking
-- became confirmed.
CREATE OR REPLACE FUNCTION confirm_gateway_payment(p_payment_id BIGINT, p_gateway_ref TEXT, p_success BOOLEAN)
RETURNS BOOLEAN LANGUAGE plpgsql AS $$
DECLARE v_bid BIGINT; v_pay payment%ROWTYPE; v_b booking%ROWTYPE; v_paid NUMERIC;
BEGIN
    -- lock order: booking first, then payment
    SELECT booking_id INTO v_bid FROM payment WHERE payment_id = p_payment_id;
    IF NOT FOUND THEN RAISE EXCEPTION 'PAYMENT_NOT_FOUND: %', p_payment_id; END IF;
    SELECT * INTO v_b FROM booking WHERE booking_id = v_bid FOR UPDATE;
    SELECT * INTO v_pay FROM payment WHERE payment_id = p_payment_id FOR UPDATE;
    IF v_pay.method <> 'gateway' OR v_pay.status <> 'initiated' THEN
        RAISE EXCEPTION 'PAYMENT_NOT_PENDING: payment % cannot be confirmed', p_payment_id;
    END IF;

    IF NOT p_success THEN
        UPDATE payment SET status = 'failed', gateway_ref = p_gateway_ref WHERE payment_id = p_payment_id;
        RETURN FALSE;               -- booking stays pending: the user may retry until it expires
    END IF;

    UPDATE payment SET status = 'success', paid_at = now(), gateway_ref = p_gateway_ref
     WHERE payment_id = p_payment_id;

    IF v_b.status = 'pending' AND v_b.expires_at <= now() THEN
        PERFORM release_booking(v_bid, 'expired');                 -- late callback: refund everything
        RETURN FALSE;
    ELSIF v_b.status <> 'pending' THEN
        PERFORM wallet_apply(v_b.user_id, 'refund', v_pay.amount, p_payment_id, NULL);
        RETURN FALSE;               -- money arrived for a dead booking: credit the wallet
    END IF;

    SELECT COALESCE(sum(amount), 0) INTO v_paid FROM payment
     WHERE booking_id = v_bid AND status = 'success';
    IF v_paid >= v_b.total_amount THEN
        PERFORM finalize_booking(v_bid);
        RETURN TRUE;
    END IF;
    RETURN FALSE;
END $$;

-- =====================================================================
-- 6. CANCEL AND REFUND (BR11, BR12)
--    refund = (share of the amount really paid for this ticket,
--              i.e. coupon discount is deducted proportionally)
--             x (100 - penalty)%
-- =====================================================================
CREATE OR REPLACE FUNCTION cancel_ticket(p_actor_id BIGINT, p_ticket_id BIGINT, p_destination TEXT DEFAULT 'wallet')
RETURNS BIGINT LANGUAGE plpgsql AS $$
DECLARE
    v_bid BIGINT; v_t ticket%ROWTYPE; v_b booking%ROWTYPE;
    v_pen INT; v_share NUMERIC; v_amount NUMERIC; v_refund BIGINT;
BEGIN
    IF p_destination NOT IN ('wallet','bank') THEN
        RAISE EXCEPTION 'BAD_DESTINATION: use wallet or bank';
    END IF;
    SELECT booking_id INTO v_bid FROM ticket WHERE ticket_id = p_ticket_id;
    IF NOT FOUND THEN RAISE EXCEPTION 'TICKET_NOT_FOUND: %', p_ticket_id; END IF;
    SELECT * INTO v_b FROM booking WHERE booking_id = v_bid FOR UPDATE;
    SELECT * INTO v_t FROM ticket  WHERE ticket_id = p_ticket_id FOR UPDATE;

    IF v_b.user_id <> p_actor_id AND NOT EXISTS (
           SELECT 1 FROM user_role ur JOIN role r USING (role_id)
            WHERE ur.user_id = p_actor_id AND r.name IN ('support','admin')) THEN
        RAISE EXCEPTION 'FORBIDDEN: only the owner, support or admin can cancel this ticket';
    END IF;
    IF v_t.status <> 'issued' THEN
        RAISE EXCEPTION 'TICKET_NOT_CANCELLABLE: status is %', v_t.status;
    END IF;

    v_pen    := get_penalty_percent(v_t.trip_id);                         -- raises if departed
    v_share  := CASE WHEN v_b.subtotal = 0 THEN 0
                     ELSE round(v_t.price_paid * v_b.total_amount / v_b.subtotal) END;
    v_amount := floor(v_share * (100 - v_pen) / 100);

    INSERT INTO refund (ticket_id, penalty_percent, refund_amount, destination, status)
    VALUES (p_ticket_id, v_pen, v_amount, p_destination,
            CASE WHEN p_destination = 'wallet' THEN 'completed' ELSE 'pending' END)
    RETURNING refund_id INTO v_refund;

    IF p_destination = 'wallet' AND v_amount > 0 THEN
        PERFORM wallet_apply(v_b.user_id, 'refund', v_amount, NULL, v_refund);
    END IF;

    UPDATE ticket SET status = CASE WHEN v_amount > 0 THEN 'refunded' ELSE 'cancelled' END
     WHERE ticket_id = p_ticket_id;

    IF NOT EXISTS (SELECT 1 FROM ticket WHERE booking_id = v_bid AND status IN ('reserved','issued')) THEN
        UPDATE booking SET status = 'cancelled' WHERE booking_id = v_bid;
    END IF;
    RETURN v_refund;
END $$;

-- User cancels a booking that is still unpaid/pending
CREATE OR REPLACE FUNCTION cancel_pending_booking(p_user_id BIGINT, p_booking_id BIGINT)
RETURNS void LANGUAGE plpgsql AS $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM booking WHERE booking_id = p_booking_id AND user_id = p_user_id) THEN
        RAISE EXCEPTION 'BOOKING_NOT_FOUND: %', p_booking_id;
    END IF;
    PERFORM release_booking(p_booking_id, 'cancelled');
END $$;

-- BR2: batch cleanup, schedule every minute (pg_cron or an OS cron job):
--   SELECT cron.schedule('expire-holds', '* * * * *', 'SELECT expire_pending_bookings()');
CREATE OR REPLACE FUNCTION expire_pending_bookings() RETURNS INT
LANGUAGE plpgsql AS $$
DECLARE v_id BIGINT; v_n INT := 0;
BEGIN
    FOR v_id IN SELECT booking_id FROM booking
                 WHERE status = 'pending' AND expires_at <= now()
                   FOR UPDATE SKIP LOCKED LOOP
        PERFORM release_booking(v_id, 'expired');
        v_n := v_n + 1;
    END LOOP;
    RETURN v_n;
END $$;

-- =====================================================================
-- 7. SEARCH, VIEWS AND MATERIALIZED VIEW
-- =====================================================================
CREATE OR REPLACE VIEW v_trip_availability AS
SELECT ts.trip_id, ts.seat_class_id,
       count(*)                      AS total_seats,
       count(t.ticket_id)            AS taken_seats,
       count(*) - count(t.ticket_id) AS available_seats
  FROM trip_seat ts
  LEFT JOIN ticket t ON t.trip_seat_id = ts.trip_seat_id AND t.status IN ('reserved','issued')
 GROUP BY ts.trip_id, ts.seat_class_id;

-- The main user feature: search trips between two cities on a date
CREATE OR REPLACE FUNCTION search_trips(
    p_from_city BIGINT, p_to_city BIGINT, p_date DATE,
    p_type TEXT DEFAULT NULL, p_min_seats INT DEFAULT 1)
RETURNS TABLE (trip_id BIGINT, trip_type TEXT, provider TEXT, departure_time TIMESTAMPTZ,
               arrival_time TIMESTAMPTZ, from_station TEXT, to_station TEXT,
               min_adult_price NUMERIC, available_seats BIGINT)
LANGUAGE sql STABLE AS $$
    SELECT t.trip_id, t.trip_type, p.name, t.departure_time, t.arrival_time,
           so.name, sd.name,
           (SELECT min(f.price) FROM trip_fare f
             WHERE f.trip_id = t.trip_id AND f.passenger_category = 'adult'),
           (SELECT COALESCE(sum(a.available_seats), 0) FROM v_trip_availability a WHERE a.trip_id = t.trip_id)
      FROM trip t
      JOIN route r    ON r.route_id = t.route_id
      JOIN station so ON so.station_id = r.origin_station_id
      JOIN station sd ON sd.station_id = r.destination_station_id
      JOIN vehicle v  ON v.vehicle_id = t.vehicle_id
      JOIN provider p ON p.provider_id = v.provider_id
     WHERE so.city_id = p_from_city AND sd.city_id = p_to_city
       AND t.status = 'scheduled'
       AND t.departure_time >= GREATEST(now(), (p_date::timestamp AT TIME ZONE 'Asia/Tehran'))
       AND t.departure_time <  ((p_date + 1)::timestamp AT TIME ZONE 'Asia/Tehran')
       AND (p_type IS NULL OR t.trip_type = p_type)
       AND (SELECT COALESCE(sum(a.available_seats), 0) FROM v_trip_availability a
             WHERE a.trip_id = t.trip_id) >= p_min_seats
     ORDER BY t.departure_time
$$;

-- Daily sales report (refresh periodically; CONCURRENTLY needs the unique index)
DROP MATERIALIZED VIEW IF EXISTS mv_daily_sales;
CREATE MATERIALIZED VIEW mv_daily_sales AS
SELECT (b.created_at AT TIME ZONE 'Asia/Tehran')::date AS sale_date,
       tr.trip_type,
       count(*)           AS tickets,
       sum(t.price_paid)  AS gross_amount
  FROM ticket t
  JOIN booking b ON b.booking_id = t.booking_id
  JOIN trip tr   ON tr.trip_id = t.trip_id
 WHERE t.status = 'issued'
 GROUP BY 1, 2;
CREATE UNIQUE INDEX ux_mv_daily_sales ON mv_daily_sales (sale_date, trip_type);

COMMIT;
