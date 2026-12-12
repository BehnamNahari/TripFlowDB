BEGIN;

CREATE EXTENSION IF NOT EXISTS pgcrypto;

-- ---------------------------------------------------------------------
-- 1. ROLES (least privilege).  Passwords are NOT stored here:
--      ALTER ROLE app_api PASSWORD '...';   at deployment time.
-- ---------------------------------------------------------------------
DO $$
DECLARE r TEXT;
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'ticketing_owner') THEN
        CREATE ROLE ticketing_owner NOLOGIN;
    END IF;
    FOREACH r IN ARRAY ARRAY['app_api','support_agent','analyst','payment_gateway','scheduler','db_admin'] LOOP
        IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = r) THEN
            EXECUTE format('CREATE ROLE %I LOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS', r);
        END IF;
    END LOOP;
END $$;
GRANT ticketing_owner TO db_admin;          -- DBA = owner privileges, still not a superuser

ALTER ROLE app_api         CONNECTION LIMIT 50;
ALTER ROLE app_api         SET statement_timeout = '5s';
ALTER ROLE app_api         SET lock_timeout = '3s';
ALTER ROLE app_api         SET idle_in_transaction_session_timeout = '10s';
ALTER ROLE support_agent   CONNECTION LIMIT 10;
ALTER ROLE support_agent   SET statement_timeout = '15s';
ALTER ROLE support_agent   SET idle_in_transaction_session_timeout = '30s';
ALTER ROLE analyst         CONNECTION LIMIT 5;
ALTER ROLE analyst         SET statement_timeout = '60s';
ALTER ROLE analyst         SET idle_in_transaction_session_timeout = '60s';
ALTER ROLE payment_gateway CONNECTION LIMIT 10;
ALTER ROLE payment_gateway SET statement_timeout = '5s';
ALTER ROLE payment_gateway SET lock_timeout = '3s';
ALTER ROLE scheduler       CONNECTION LIMIT 2;
ALTER ROLE scheduler       SET statement_timeout = '300s';

-- ---------------------------------------------------------------------
-- 2. NEW OBJECTS
-- ---------------------------------------------------------------------
-- who is acting (set by the API at the start of each request)
CREATE OR REPLACE FUNCTION app_uid() RETURNS BIGINT LANGUAGE sql STABLE AS
$$ SELECT NULLIF(current_setting('app.user_id', true), '')::BIGINT $$;

CREATE TABLE IF NOT EXISTS login_attempt (
    attempt_id    BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    email         TEXT        NOT NULL,
    user_id       BIGINT,
    success       BOOLEAN     NOT NULL,
    attempted_at  TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS ix_login_attempt ON login_attempt (email, attempted_at DESC);

-- masked / anonymised views (the only way staff roles see passenger data)
CREATE OR REPLACE VIEW v_passenger_masked AS
SELECT passenger_id, owner_user_id, first_name, last_name,
       CASE WHEN national_id IS NULL THEN NULL
            ELSE left(national_id, 3) || '*****' || right(national_id, 2) END AS national_id_masked,
       CASE WHEN passport_no IS NULL THEN NULL
            ELSE left(passport_no, 1) || '*****' || right(passport_no, 2) END AS passport_masked,
       birth_date, gender, nationality
  FROM passenger;

CREATE OR REPLACE VIEW v_passenger_anonymous AS
SELECT passenger_id, owner_user_id,
       CASE WHEN age(birth_date) < interval '12 years' THEN 'under 12'
            WHEN age(birth_date) < interval '30 years' THEN '12-29'
            WHEN age(birth_date) < interval '50 years' THEN '30-49'
            ELSE '50+' END AS age_band,
       gender, nationality
  FROM passenger;

-- Money integrity: wallet.balance may change only inside wallet_apply()
CREATE OR REPLACE FUNCTION trg_wallet_guard() RETURNS trigger AS $$
BEGIN
    IF TG_OP = 'DELETE' THEN
        RAISE EXCEPTION 'WALLET_IMMUTABLE: wallets are never deleted (soft-delete the user instead)';
    END IF;
    IF NEW.user_id <> OLD.user_id THEN
        RAISE EXCEPTION 'WALLET_IMMUTABLE: a wallet cannot change owner';
    END IF;
    IF NEW.balance <> OLD.balance AND COALESCE(current_setting('app.wallet_op', true), '') <> 'on' THEN
        RAISE EXCEPTION 'WALLET_DIRECT_UPDATE: balance can only change through wallet_apply()';
    END IF;
    RETURN NEW;
END $$ LANGUAGE plpgsql;

CREATE OR REPLACE FUNCTION trg_append_only() RETURNS trigger AS $$
BEGIN
    RAISE EXCEPTION 'APPEND_ONLY: % on % is not allowed; correct mistakes with a new compensating row',
        TG_OP, TG_TABLE_NAME;
END $$ LANGUAGE plpgsql;

CREATE OR REPLACE FUNCTION trg_no_hard_delete() RETURNS trigger AS $$
BEGIN
    RAISE EXCEPTION 'NO_HARD_DELETE: rows of % are never deleted; change their status instead', TG_TABLE_NAME;
END $$ LANGUAGE plpgsql;

DROP TRIGGER IF EXISTS trg_wallet_guard ON wallet;
CREATE TRIGGER trg_wallet_guard BEFORE UPDATE OR DELETE ON wallet
    FOR EACH ROW EXECUTE FUNCTION trg_wallet_guard();
DROP TRIGGER IF EXISTS trg_ledger_append_only ON wallet_transaction;
CREATE TRIGGER trg_ledger_append_only BEFORE UPDATE OR DELETE ON wallet_transaction
    FOR EACH ROW EXECUTE FUNCTION trg_append_only();
DROP TRIGGER IF EXISTS trg_audit_append_only ON audit_log;
CREATE TRIGGER trg_audit_append_only BEFORE UPDATE OR DELETE ON audit_log
    FOR EACH ROW EXECUTE FUNCTION trg_append_only();
DROP TRIGGER IF EXISTS trg_no_delete ON booking;
CREATE TRIGGER trg_no_delete BEFORE DELETE ON booking FOR EACH ROW EXECUTE FUNCTION trg_no_hard_delete();
DROP TRIGGER IF EXISTS trg_no_delete ON ticket;
CREATE TRIGGER trg_no_delete BEFORE DELETE ON ticket  FOR EACH ROW EXECUTE FUNCTION trg_no_hard_delete();
DROP TRIGGER IF EXISTS trg_no_delete ON payment;
CREATE TRIGGER trg_no_delete BEFORE DELETE ON payment FOR EACH ROW EXECUTE FUNCTION trg_no_hard_delete();
DROP TRIGGER IF EXISTS trg_no_delete ON refund;
CREATE TRIGGER trg_no_delete BEFORE DELETE ON refund  FOR EACH ROW EXECUTE FUNCTION trg_no_hard_delete();

-- Reconciliation job: wallet balance must equal the ledger (should return 0 rows)
CREATE OR REPLACE FUNCTION check_wallet_integrity()
RETURNS TABLE (wallet_id BIGINT, balance NUMERIC, ledger_balance NUMERIC) LANGUAGE sql STABLE AS $$
    SELECT w.wallet_id, w.balance,
           COALESCE(sum(CASE WHEN t.tx_type = 'payment' THEN -t.amount ELSE t.amount END), 0)
      FROM wallet w LEFT JOIN wallet_transaction t ON t.wallet_id = w.wallet_id
     GROUP BY w.wallet_id, w.balance
    HAVING w.balance <> COALESCE(sum(CASE WHEN t.tx_type = 'payment' THEN -t.amount ELSE t.amount END), 0)
$$;

-- ---------------------------------------------------------------------
-- 3. SCHEMA "api": the ONLY door for the application.
--    Customer functions take the user from app.user_id, never from a
--    parameter, so a caller cannot act on behalf of somebody else.
-- ---------------------------------------------------------------------
CREATE SCHEMA IF NOT EXISTS api;

CREATE OR REPLACE FUNCTION api.actor() RETURNS BIGINT
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public, pg_temp AS $$
DECLARE v BIGINT := app_uid();
BEGIN
    IF v IS NULL THEN
        RAISE EXCEPTION 'NO_ACTOR: the API must set app.user_id before calling';
    END IF;
    IF NOT EXISTS (SELECT 1 FROM app_user WHERE user_id = v AND status = 'active') THEN
        RAISE EXCEPTION 'NO_ACTOR: user % is not active', v;
    END IF;
    RETURN v;
END $$;

CREATE OR REPLACE FUNCTION api.search_trips(p_from_city BIGINT, p_to_city BIGINT, p_date DATE,
                                            p_type TEXT DEFAULT NULL, p_min_seats INT DEFAULT 1)
RETURNS TABLE (trip_id BIGINT, trip_type TEXT, provider TEXT, departure_time TIMESTAMPTZ,
               arrival_time TIMESTAMPTZ, from_station TEXT, to_station TEXT,
               min_adult_price NUMERIC, available_seats BIGINT)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public, pg_temp AS
$$ SELECT * FROM public.search_trips(p_from_city, p_to_city, p_date, p_type, p_min_seats) $$;

CREATE OR REPLACE FUNCTION api.create_booking(p_trip_id BIGINT, p_items JSONB) RETURNS BIGINT
LANGUAGE sql SECURITY DEFINER SET search_path = public, pg_temp AS
$$ SELECT public.create_booking(api.actor(), p_trip_id, p_items) $$;

CREATE OR REPLACE FUNCTION api.apply_coupon(p_booking_id BIGINT, p_code TEXT) RETURNS NUMERIC
LANGUAGE sql SECURITY DEFINER SET search_path = public, pg_temp AS
$$ SELECT public.apply_coupon(api.actor(), p_booking_id, p_code) $$;

CREATE OR REPLACE FUNCTION api.pay_booking(p_booking_id BIGINT, p_wallet_amount NUMERIC DEFAULT 0) RETURNS BIGINT
LANGUAGE sql SECURITY DEFINER SET search_path = public, pg_temp AS
$$ SELECT public.pay_booking(api.actor(), p_booking_id, p_wallet_amount) $$;

CREATE OR REPLACE FUNCTION api.cancel_ticket(p_ticket_id BIGINT, p_destination TEXT DEFAULT 'wallet') RETURNS BIGINT
LANGUAGE sql SECURITY DEFINER SET search_path = public, pg_temp AS
$$ SELECT public.cancel_ticket(api.actor(), p_ticket_id, p_destination) $$;

CREATE OR REPLACE FUNCTION api.cancel_pending_booking(p_booking_id BIGINT) RETURNS void
LANGUAGE sql SECURITY DEFINER SET search_path = public, pg_temp AS
$$ SELECT public.cancel_pending_booking(api.actor(), p_booking_id) $$;

-- support staff cancelling on behalf of a customer (cancel_ticket itself checks the support/admin role)
CREATE OR REPLACE FUNCTION api.staff_cancel_ticket(p_ticket_id BIGINT, p_destination TEXT DEFAULT 'wallet') RETURNS BIGINT
LANGUAGE sql SECURITY DEFINER SET search_path = public, pg_temp AS
$$ SELECT public.cancel_ticket(api.actor(), p_ticket_id, p_destination) $$;

-- Registration: the password is hashed with bcrypt (cost 12) INSIDE the database.
CREATE OR REPLACE FUNCTION api.register_user(p_email TEXT, p_phone TEXT, p_password TEXT, p_first TEXT, p_last TEXT)
RETURNS BIGINT LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp AS $$
DECLARE v BIGINT;
BEGIN
    IF p_password IS NULL OR length(p_password) < 8 THEN
        RAISE EXCEPTION 'WEAK_PASSWORD: use at least 8 characters';
    END IF;
    BEGIN
        INSERT INTO app_user (email, phone, password_hash, first_name, last_name)
        VALUES (lower(trim(p_email)), trim(p_phone), crypt(p_password, gen_salt('bf', 12)), p_first, p_last)
        RETURNING user_id INTO v;
    EXCEPTION
        WHEN unique_violation THEN RAISE EXCEPTION 'EMAIL_OR_PHONE_TAKEN: this email or phone is already registered';
        WHEN check_violation  THEN RAISE EXCEPTION 'BAD_INPUT: email format is invalid';
    END;
    RETURN v;
END $$;

-- Login check with lock-out: 5 failures in 15 minutes lock the account.
-- Returns user_id, or NULL for wrong credentials (never says which part was wrong).
CREATE OR REPLACE FUNCTION api.login(p_email TEXT, p_password TEXT)
RETURNS BIGINT LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp AS $$
DECLARE
    v_email TEXT := lower(trim(p_email));
    v_u app_user%ROWTYPE; v_fail INT; v_last_ok TIMESTAMPTZ; v_ok BOOLEAN := false;
BEGIN
    SELECT max(attempted_at) INTO v_last_ok FROM login_attempt WHERE email = v_email AND success;
    SELECT count(*) INTO v_fail FROM login_attempt
     WHERE email = v_email AND NOT success AND attempted_at > now() - interval '15 minutes'
       AND attempted_at > COALESCE(v_last_ok, '-infinity'::timestamptz);
    IF v_fail >= 5 THEN
        RAISE EXCEPTION 'ACCOUNT_LOCKED: too many failed attempts, try again in 15 minutes';
    END IF;
    SELECT * INTO v_u FROM app_user WHERE lower(email) = v_email AND status = 'active';
    IF FOUND THEN
        BEGIN v_ok := (v_u.password_hash = crypt(p_password, v_u.password_hash));
        EXCEPTION WHEN others THEN v_ok := false; END;
    ELSE
        PERFORM crypt(p_password, gen_salt('bf', 12));      -- same cost: no timing hint about unknown emails
    END IF;
    INSERT INTO login_attempt (email, user_id, success) VALUES (v_email, CASE WHEN v_ok THEN v_u.user_id END, v_ok);
    RETURN CASE WHEN v_ok THEN v_u.user_id END;
END $$;

-- Functions that other roles call directly must run with the owner's rights
ALTER FUNCTION public.confirm_gateway_payment(BIGINT, TEXT, BOOLEAN) SECURITY DEFINER SET search_path = public, pg_temp;
ALTER FUNCTION public.wallet_deposit(BIGINT, NUMERIC)                SECURITY DEFINER SET search_path = public, pg_temp;
ALTER FUNCTION public.expire_pending_bookings()                      SECURITY DEFINER SET search_path = public, pg_temp;
ALTER FUNCTION public.refresh_sales_report()                         SECURITY DEFINER SET search_path = public, pg_temp;
ALTER FUNCTION public.audit_row()                                    SECURITY DEFINER SET search_path = public, pg_temp;
ALTER FUNCTION public.check_wallet_integrity()                      SECURITY DEFINER SET search_path = public, pg_temp;

-- ---------------------------------------------------------------------
-- 4. OWNERSHIP and PUBLIC lock-down
--    (our objects only; extension functions such as crypt() are untouched)
-- ---------------------------------------------------------------------
ALTER SCHEMA api OWNER TO ticketing_owner;
DO $$
DECLARE o RECORD;
BEGIN
    FOR o IN SELECT c.oid::regclass AS rel,
                    CASE c.relkind WHEN 'v' THEN 'VIEW' WHEN 'm' THEN 'MATERIALIZED VIEW' ELSE 'TABLE' END AS kind
               FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
              WHERE n.nspname = 'public' AND c.relkind IN ('r','p','v','m')
                AND NOT EXISTS (SELECT 1 FROM pg_depend d WHERE d.classid = 'pg_class'::regclass AND d.objid = c.oid AND d.deptype = 'e')
    LOOP
        EXECUTE format('ALTER %s %s OWNER TO ticketing_owner', o.kind, o.rel);
    END LOOP;
    FOR o IN SELECT p.oid::regprocedure AS fn
               FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
              WHERE n.nspname IN ('public','api') AND p.prokind = 'f'
                AND NOT EXISTS (SELECT 1 FROM pg_depend d WHERE d.classid = 'pg_proc'::regclass AND d.objid = p.oid AND d.deptype = 'e')
    LOOP
        EXECUTE format('ALTER FUNCTION %s OWNER TO ticketing_owner', o.fn);
        EXECUTE format('REVOKE ALL ON FUNCTION %s FROM PUBLIC', o.fn);
    END LOOP;
END $$;

REVOKE ALL ON SCHEMA public FROM PUBLIC;
-- the OWNER must keep access to its own schema, otherwise every SECURITY DEFINER
-- function (they run as the owner) stops finding its tables
GRANT USAGE, CREATE ON SCHEMA public TO ticketing_owner;
REVOKE ALL ON ALL TABLES IN SCHEMA public FROM PUBLIC;
REVOKE ALL ON ALL TABLES IN SCHEMA public FROM app_api, support_agent, analyst, payment_gateway, scheduler;
GRANT USAGE ON SCHEMA public TO app_api, support_agent, analyst, payment_gateway, scheduler;
GRANT USAGE ON SCHEMA api    TO app_api, support_agent;

-- ---------------------------------------------------------------------
-- 5. ROW-LEVEL SECURITY
-- ---------------------------------------------------------------------
DO $$ DECLARE r RECORD;
BEGIN
    FOR r IN SELECT policyname, tablename FROM pg_policies WHERE schemaname = 'public' LOOP
        EXECUTE format('DROP POLICY %I ON %I', r.policyname, r.tablename);
    END LOOP;
END $$;

ALTER TABLE app_user           ENABLE ROW LEVEL SECURITY;
ALTER TABLE passenger          ENABLE ROW LEVEL SECURITY;
ALTER TABLE booking            ENABLE ROW LEVEL SECURITY;
ALTER TABLE ticket             ENABLE ROW LEVEL SECURITY;
ALTER TABLE payment            ENABLE ROW LEVEL SECURITY;
ALTER TABLE refund             ENABLE ROW LEVEL SECURITY;
ALTER TABLE coupon_usage       ENABLE ROW LEVEL SECURITY;
ALTER TABLE wallet             ENABLE ROW LEVEL SECURITY;
ALTER TABLE wallet_transaction ENABLE ROW LEVEL SECURITY;
ALTER TABLE review             ENABLE ROW LEVEL SECURITY;
ALTER TABLE support_case       ENABLE ROW LEVEL SECURITY;
ALTER TABLE support_message    ENABLE ROW LEVEL SECURITY;
-- (the owner and its members bypass RLS; that is what lets api.* functions work)

-- customers (app_api): only their own rows.  Policies chain: ticket -> booking -> user
CREATE POLICY p_user_api      ON app_user FOR SELECT TO app_api USING (user_id = app_uid());
CREATE POLICY p_user_api_upd  ON app_user FOR UPDATE TO app_api USING (user_id = app_uid()) WITH CHECK (user_id = app_uid());
CREATE POLICY p_passenger_api ON passenger FOR ALL TO app_api
    USING (owner_user_id = app_uid()) WITH CHECK (owner_user_id = app_uid());
CREATE POLICY p_booking_api   ON booking FOR SELECT TO app_api USING (user_id = app_uid());
CREATE POLICY p_ticket_api    ON ticket  FOR SELECT TO app_api
    USING (EXISTS (SELECT 1 FROM booking b WHERE b.booking_id = ticket.booking_id));
CREATE POLICY p_payment_api   ON payment FOR SELECT TO app_api
    USING (EXISTS (SELECT 1 FROM booking b WHERE b.booking_id = payment.booking_id));
CREATE POLICY p_refund_api    ON refund  FOR SELECT TO app_api
    USING (EXISTS (SELECT 1 FROM ticket t WHERE t.ticket_id = refund.ticket_id));
CREATE POLICY p_cusage_api    ON coupon_usage FOR SELECT TO app_api USING (user_id = app_uid());
CREATE POLICY p_wallet_api    ON wallet FOR SELECT TO app_api USING (user_id = app_uid());
CREATE POLICY p_wtx_api       ON wallet_transaction FOR SELECT TO app_api
    USING (EXISTS (SELECT 1 FROM wallet w WHERE w.wallet_id = wallet_transaction.wallet_id));
CREATE POLICY p_review_api_r  ON review FOR SELECT TO app_api USING (true);              -- reviews are public
CREATE POLICY p_review_api_w  ON review FOR INSERT TO app_api WITH CHECK (user_id = app_uid());
CREATE POLICY p_case_api_r    ON support_case FOR SELECT TO app_api USING (user_id = app_uid());
CREATE POLICY p_case_api_w    ON support_case FOR INSERT TO app_api
    WITH CHECK (user_id = app_uid()
                AND (booking_id IS NULL OR EXISTS (SELECT 1 FROM booking b WHERE b.booking_id = support_case.booking_id)));
CREATE POLICY p_msg_api_r     ON support_message FOR SELECT TO app_api
    USING (EXISTS (SELECT 1 FROM support_case c WHERE c.case_id = support_message.case_id));
CREATE POLICY p_msg_api_w     ON support_message FOR INSERT TO app_api
    WITH CHECK (sender_id = app_uid()
                AND EXISTS (SELECT 1 FROM support_case c WHERE c.case_id = support_message.case_id));

-- staff: all rows of the tables they were granted (column / view limits do the rest)
CREATE POLICY p_user_staff    ON app_user           FOR SELECT TO support_agent, analyst USING (true);
CREATE POLICY p_booking_staff ON booking            FOR SELECT TO support_agent, analyst USING (true);
CREATE POLICY p_ticket_staff  ON ticket             FOR SELECT TO support_agent, analyst USING (true);
CREATE POLICY p_payment_staff ON payment            FOR SELECT TO support_agent, analyst USING (true);
CREATE POLICY p_refund_staff  ON refund             FOR SELECT TO support_agent, analyst USING (true);
CREATE POLICY p_cusage_staff  ON coupon_usage       FOR SELECT TO support_agent, analyst USING (true);
CREATE POLICY p_wtx_staff     ON wallet_transaction FOR SELECT TO support_agent, analyst USING (true);
CREATE POLICY p_review_staff  ON review             FOR SELECT TO support_agent, analyst USING (true);
CREATE POLICY p_wallet_support ON wallet            FOR SELECT TO support_agent USING (true);
CREATE POLICY p_case_support  ON support_case       FOR SELECT TO support_agent, analyst USING (true);
CREATE POLICY p_case_support_u ON support_case      FOR UPDATE TO support_agent USING (true) WITH CHECK (true);
CREATE POLICY p_msg_support_r ON support_message    FOR SELECT TO support_agent USING (true);
CREATE POLICY p_msg_support_w ON support_message    FOR INSERT TO support_agent WITH CHECK (sender_id = app_uid());

-- ---------------------------------------------------------------------
-- 6. GRANTS
-- ---------------------------------------------------------------------
GRANT EXECUTE ON FUNCTION app_uid() TO app_api, support_agent, analyst;

-- public reference data (no secrets in these)
GRANT SELECT ON city, station, provider, vehicle, route, trip, flight_trip, train_trip, bus_trip,
                seat_class, trip_seat, trip_fare, cancellation_policy, v_trip_availability
      TO app_api, support_agent, analyst;

-- customers
GRANT SELECT (user_id, email, phone, first_name, last_name, status, created_at) ON app_user TO app_api;   -- never password_hash
GRANT UPDATE (first_name, last_name, phone) ON app_user TO app_api;
GRANT SELECT, INSERT, UPDATE, DELETE ON passenger TO app_api;
GRANT SELECT ON booking, ticket, payment, refund, coupon_usage, wallet, wallet_transaction,
                review, support_case, support_message TO app_api;
GRANT INSERT (booking_id, user_id, rating, comment) ON review TO app_api;
GRANT INSERT (user_id, booking_id, subject)         ON support_case TO app_api;
GRANT INSERT (case_id, sender_id, body)             ON support_message TO app_api;
GRANT EXECUTE ON FUNCTION
    api.search_trips(BIGINT, BIGINT, DATE, TEXT, INT), api.create_booking(BIGINT, JSONB),
    api.apply_coupon(BIGINT, TEXT), api.pay_booking(BIGINT, NUMERIC),
    api.cancel_ticket(BIGINT, TEXT), api.cancel_pending_booking(BIGINT),
    api.register_user(TEXT, TEXT, TEXT, TEXT, TEXT), api.login(TEXT, TEXT)
  TO app_api;

-- support agents: read operational data, masked passenger data, work on cases
GRANT SELECT (user_id, email, phone, first_name, last_name, status, created_at) ON app_user TO support_agent;
GRANT SELECT ON booking, ticket, payment, refund, coupon_usage, wallet, wallet_transaction,
                review, support_case, support_message, v_passenger_masked TO support_agent;
GRANT UPDATE (status, priority, assigned_to) ON support_case TO support_agent;
GRANT INSERT (case_id, sender_id, body)      ON support_message TO support_agent;
GRANT EXECUTE ON FUNCTION api.search_trips(BIGINT, BIGINT, DATE, TEXT, INT), api.staff_cancel_ticket(BIGINT, TEXT)
  TO support_agent;

-- analysts: read-only, NO personal data (no email/phone/names, no gateway refs, no message bodies, no audit)
GRANT SELECT (user_id, status, created_at) ON app_user TO analyst;
GRANT SELECT (payment_id, booking_id, method, amount, status, paid_at, created_at) ON payment TO analyst;
GRANT SELECT ON booking, ticket, refund, coupon, coupon_usage, wallet_transaction, review,
                v_passenger_anonymous, mv_daily_sales, v_booking_funnel TO analyst;
GRANT SELECT (case_id, user_id, booking_id, subject, status, priority, created_at) ON support_case TO analyst;

-- machine roles
GRANT EXECUTE ON FUNCTION public.confirm_gateway_payment(BIGINT, TEXT, BOOLEAN),
                          public.wallet_deposit(BIGINT, NUMERIC) TO payment_gateway;
GRANT EXECUTE ON FUNCTION public.expire_pending_bookings(), public.refresh_sales_report(),
                          public.check_wallet_integrity() TO scheduler;

COMMIT;
