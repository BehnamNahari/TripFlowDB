BEGIN;

CREATE EXTENSION IF NOT EXISTS btree_gist;   -- needed by EXCLUDE constraint

-- ---------------------------------------------------------------------
-- Generic helper: keep updated_at fresh
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION set_updated_at() RETURNS trigger AS $$
BEGIN
    NEW.updated_at := now();
    RETURN NEW;
END;
$$ LANGUAGE plpgsql;

-- =====================================================================
-- GROUP A: USERS
-- =====================================================================
CREATE TABLE app_user (
    user_id        BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    email          TEXT        NOT NULL,
    phone          TEXT        NOT NULL UNIQUE,
    password_hash  TEXT        NOT NULL,          -- never store plain text
    first_name     TEXT        NOT NULL,
    last_name      TEXT        NOT NULL,
    status         TEXT        NOT NULL DEFAULT 'active'
                   CHECK (status IN ('active','suspended','deleted')),
    created_at     TIMESTAMPTZ NOT NULL DEFAULT now(),
    updated_at     TIMESTAMPTZ NOT NULL DEFAULT now(),
    deleted_at     TIMESTAMPTZ,                   -- soft delete
    CHECK (email ~* '^[^@\s]+@[^@\s]+\.[^@\s]+$'),
    CHECK ((status = 'deleted') = (deleted_at IS NOT NULL))
);
-- case-insensitive unique email
CREATE UNIQUE INDEX ux_app_user_email ON app_user (lower(email));

CREATE TABLE role (
    role_id  BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    name     TEXT NOT NULL UNIQUE
);

CREATE TABLE user_role (
    user_id  BIGINT NOT NULL REFERENCES app_user(user_id) ON DELETE CASCADE,
    role_id  BIGINT NOT NULL REFERENCES role(role_id)     ON DELETE RESTRICT,
    PRIMARY KEY (user_id, role_id)
);

CREATE TABLE passenger (
    passenger_id   BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    owner_user_id  BIGINT NOT NULL REFERENCES app_user(user_id),
    first_name     TEXT   NOT NULL,
    last_name      TEXT   NOT NULL,
    national_id    TEXT,
    passport_no    TEXT,
    birth_date     DATE   NOT NULL CHECK (birth_date <= CURRENT_DATE),
    gender         TEXT   NOT NULL CHECK (gender IN ('male','female')),
    nationality    TEXT   NOT NULL DEFAULT 'IR',
    created_at     TIMESTAMPTZ NOT NULL DEFAULT now(),
    updated_at     TIMESTAMPTZ NOT NULL DEFAULT now(),
    CHECK (national_id IS NOT NULL OR passport_no IS NOT NULL),
    UNIQUE (owner_user_id, national_id),
    UNIQUE (owner_user_id, passport_no)
);

-- =====================================================================
-- GROUP B: GEOGRAPHY AND PROVIDERS
-- =====================================================================
CREATE TABLE city (
    city_id   BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    name_fa   TEXT NOT NULL,
    name_en   TEXT,
    province  TEXT NOT NULL,
    UNIQUE (name_fa, province)
);

CREATE TABLE station (
    station_id    BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    city_id       BIGINT NOT NULL REFERENCES city(city_id),
    station_type  TEXT   NOT NULL
                  CHECK (station_type IN ('airport','train_station','bus_terminal')),
    name          TEXT   NOT NULL,
    code          TEXT   UNIQUE                     -- e.g. IKA, THR
);

CREATE TABLE provider (
    provider_id    BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    name           TEXT NOT NULL UNIQUE,
    provider_type  TEXT NOT NULL
                   CHECK (provider_type IN ('airline','rail','bus_company')),
    phone          TEXT,
    email          TEXT,
    is_active      BOOLEAN NOT NULL DEFAULT TRUE
);

CREATE TABLE vehicle (
    vehicle_id         BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    provider_id        BIGINT NOT NULL REFERENCES provider(provider_id),
    vehicle_type       TEXT   NOT NULL CHECK (vehicle_type IN ('airplane','train','bus')),
    model              TEXT,
    registration_code  TEXT   NOT NULL UNIQUE,
    capacity           INT    NOT NULL CHECK (capacity > 0)
);

CREATE TABLE route (
    route_id               BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    origin_station_id      BIGINT NOT NULL REFERENCES station(station_id),
    destination_station_id BIGINT NOT NULL REFERENCES station(station_id),
    distance_km            INT CHECK (distance_km > 0),
    CHECK (origin_station_id <> destination_station_id),
    UNIQUE (origin_station_id, destination_station_id)
);

-- =====================================================================
-- GROUP C: TRIPS (supertype + subtypes)
-- =====================================================================
CREATE TABLE trip (
    trip_id         BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    trip_type       TEXT   NOT NULL CHECK (trip_type IN ('flight','train','bus')),
    vehicle_id      BIGINT NOT NULL REFERENCES vehicle(vehicle_id),
    route_id        BIGINT NOT NULL REFERENCES route(route_id),
    departure_time  TIMESTAMPTZ NOT NULL,
    arrival_time    TIMESTAMPTZ NOT NULL,
    status          TEXT   NOT NULL DEFAULT 'scheduled'
                    CHECK (status IN ('scheduled','cancelled','departed','completed')),
    created_at      TIMESTAMPTZ NOT NULL DEFAULT now(),
    updated_at      TIMESTAMPTZ NOT NULL DEFAULT now(),
    CHECK (arrival_time > departure_time),
    UNIQUE (trip_id, trip_type)          -- target of composite FK from subtypes
);

-- Disjointness is guaranteed structurally: each subtype row carries a fixed
-- trip_type and references (trip_id, trip_type) of the supertype.
CREATE TABLE flight_trip (
    trip_id              BIGINT PRIMARY KEY,
    trip_type            TEXT   NOT NULL DEFAULT 'flight' CHECK (trip_type = 'flight'),
    flight_number        TEXT   NOT NULL,
    terminal             TEXT,
    baggage_allowance_kg INT    CHECK (baggage_allowance_kg >= 0),
    FOREIGN KEY (trip_id, trip_type) REFERENCES trip (trip_id, trip_type) ON DELETE CASCADE
);

CREATE TABLE train_trip (
    trip_id          BIGINT PRIMARY KEY,
    trip_type        TEXT   NOT NULL DEFAULT 'train' CHECK (trip_type = 'train'),
    train_number     TEXT   NOT NULL,
    has_meal         BOOLEAN NOT NULL DEFAULT FALSE,
    compartment_type TEXT,
    FOREIGN KEY (trip_id, trip_type) REFERENCES trip (trip_id, trip_type) ON DELETE CASCADE
);

CREATE TABLE bus_trip (
    trip_id    BIGINT PRIMARY KEY,
    trip_type  TEXT   NOT NULL DEFAULT 'bus' CHECK (trip_type = 'bus'),
    bus_class  TEXT   NOT NULL CHECK (bus_class IN ('standard','vip','sleeper')),
    has_wc     BOOLEAN NOT NULL DEFAULT FALSE,
    has_wifi   BOOLEAN NOT NULL DEFAULT FALSE,
    FOREIGN KEY (trip_id, trip_type) REFERENCES trip (trip_id, trip_type) ON DELETE CASCADE
);

CREATE TABLE seat_class (
    seat_class_id  BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    trip_type      TEXT NOT NULL CHECK (trip_type IN ('flight','train','bus')),
    name           TEXT NOT NULL,
    UNIQUE (trip_type, name)
);

CREATE TABLE trip_seat (
    trip_seat_id   BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    trip_id        BIGINT NOT NULL REFERENCES trip(trip_id) ON DELETE CASCADE,
    seat_class_id  BIGINT NOT NULL REFERENCES seat_class(seat_class_id),
    seat_number    TEXT   NOT NULL,
    UNIQUE (trip_id, seat_number),
    UNIQUE (trip_seat_id, trip_id)       -- target of composite FK from ticket
);
-- NOTE: no "status" column here on purpose: availability is derived from
-- ticket (single source of truth).

CREATE TABLE trip_fare (
    trip_id             BIGINT NOT NULL REFERENCES trip(trip_id) ON DELETE CASCADE,
    seat_class_id       BIGINT NOT NULL REFERENCES seat_class(seat_class_id),
    passenger_category  TEXT   NOT NULL CHECK (passenger_category IN ('adult','child','infant')),
    price               NUMERIC(14,0) NOT NULL CHECK (price >= 0),
    PRIMARY KEY (trip_id, seat_class_id, passenger_category)
);

-- =====================================================================
-- GROUP D: BOOKING AND TICKETS
-- =====================================================================
CREATE TABLE booking (
    booking_id       BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    user_id          BIGINT NOT NULL REFERENCES app_user(user_id),
    status           TEXT   NOT NULL DEFAULT 'pending'
                     CHECK (status IN ('pending','confirmed','expired','cancelled')),
    expires_at       TIMESTAMPTZ,                          -- BR2: hold window
    subtotal         NUMERIC(14,0) NOT NULL CHECK (subtotal >= 0),
    discount_amount  NUMERIC(14,0) NOT NULL DEFAULT 0 CHECK (discount_amount >= 0),
    total_amount     NUMERIC(14,0) NOT NULL CHECK (total_amount >= 0),
    created_at       TIMESTAMPTZ NOT NULL DEFAULT now(),
    updated_at       TIMESTAMPTZ NOT NULL DEFAULT now(),
    CHECK (discount_amount <= subtotal),
    CHECK (total_amount = subtotal - discount_amount),     -- BR7 consistency
    CHECK (status <> 'pending' OR expires_at IS NOT NULL),
    UNIQUE (booking_id, user_id)         -- target of composite FKs (review, coupon_usage)
);

CREATE TABLE ticket (
    ticket_id           BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    booking_id          BIGINT NOT NULL REFERENCES booking(booking_id),
    passenger_id        BIGINT NOT NULL REFERENCES passenger(passenger_id),
    trip_id             BIGINT NOT NULL REFERENCES trip(trip_id),
    trip_seat_id        BIGINT,                            -- NULL for infants (BR5)
    seat_class_id       BIGINT NOT NULL REFERENCES seat_class(seat_class_id),
    passenger_category  TEXT   NOT NULL CHECK (passenger_category IN ('adult','child','infant')),
    price_paid          NUMERIC(14,0) NOT NULL CHECK (price_paid >= 0),  -- BR7 (denormalized)
    ticket_number       TEXT   UNIQUE,                     -- assigned when issued
    status              TEXT   NOT NULL DEFAULT 'reserved'
                        CHECK (status IN ('reserved','issued','cancelled','refunded')),
    created_at          TIMESTAMPTZ NOT NULL DEFAULT now(),
    updated_at          TIMESTAMPTZ NOT NULL DEFAULT now(),
    -- seat must belong to the same trip as the ticket
    FOREIGN KEY (trip_seat_id, trip_id) REFERENCES trip_seat (trip_seat_id, trip_id),
    -- BR5: infants have no seat, everyone else must have one
    CHECK ((passenger_category = 'infant') = (trip_seat_id IS NULL)),
    -- a passenger appears once per booking
    UNIQUE (booking_id, passenger_id),
    CHECK ((status = 'issued') = (ticket_number IS NOT NULL) OR status IN ('cancelled','refunded'))
);
-- BR1: a seat can have at most one ACTIVE ticket
CREATE UNIQUE INDEX ux_ticket_active_seat
    ON ticket (trip_seat_id)
    WHERE status IN ('reserved','issued') AND trip_seat_id IS NOT NULL;

-- =====================================================================
-- GROUP E: FINANCE
-- =====================================================================
CREATE TABLE payment (
    payment_id   BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    booking_id   BIGINT NOT NULL REFERENCES booking(booking_id),
    method       TEXT   NOT NULL CHECK (method IN ('gateway','wallet')),
    amount       NUMERIC(14,0) NOT NULL CHECK (amount > 0),
    status       TEXT   NOT NULL DEFAULT 'initiated'
                 CHECK (status IN ('initiated','success','failed')),
    gateway_ref  TEXT,
    paid_at      TIMESTAMPTZ,
    created_at   TIMESTAMPTZ NOT NULL DEFAULT now(),
    CHECK (status <> 'success' OR paid_at IS NOT NULL),
    -- only a SUCCESSFUL gateway payment must carry the bank reference
    -- (an abandoned/expired one fails without ever reaching the bank)
    CHECK (method <> 'gateway' OR status <> 'success' OR gateway_ref IS NOT NULL)
);

CREATE TABLE wallet (
    wallet_id   BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    user_id     BIGINT NOT NULL UNIQUE REFERENCES app_user(user_id),   -- 1:1
    balance     NUMERIC(14,0) NOT NULL DEFAULT 0 CHECK (balance >= 0), -- BR10
    updated_at  TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE TABLE coupon (
    coupon_id       BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    code            TEXT   NOT NULL UNIQUE,
    discount_type   TEXT   NOT NULL CHECK (discount_type IN ('percent','fixed')),
    discount_value  NUMERIC(14,0) NOT NULL CHECK (discount_value > 0),
    max_discount    NUMERIC(14,0) CHECK (max_discount > 0),
    min_purchase    NUMERIC(14,0) NOT NULL DEFAULT 0 CHECK (min_purchase >= 0),
    valid_from      TIMESTAMPTZ NOT NULL,
    valid_to        TIMESTAMPTZ NOT NULL,
    max_total_uses  INT CHECK (max_total_uses > 0),
    per_user_limit  INT NOT NULL DEFAULT 1 CHECK (per_user_limit > 0),
    is_active       BOOLEAN NOT NULL DEFAULT TRUE,
    CHECK (valid_to > valid_from),
    CHECK (discount_type <> 'percent' OR discount_value <= 100)
);

CREATE TABLE coupon_usage (
    usage_id    BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    coupon_id   BIGINT NOT NULL REFERENCES coupon(coupon_id),
    user_id     BIGINT NOT NULL REFERENCES app_user(user_id),
    booking_id  BIGINT NOT NULL UNIQUE,                    -- one coupon per booking
    used_at     TIMESTAMPTZ NOT NULL DEFAULT now(),
    -- the booking must belong to the same user who used the coupon
    FOREIGN KEY (booking_id, user_id) REFERENCES booking (booking_id, user_id)
);

CREATE TABLE cancellation_policy (
    policy_id         BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    trip_type         TEXT NOT NULL CHECK (trip_type IN ('flight','train','bus')),
    min_hours_before  INT  NOT NULL CHECK (min_hours_before >= 0),
    max_hours_before  INT,                                  -- NULL = open-ended
    penalty_percent   INT  NOT NULL CHECK (penalty_percent BETWEEN 0 AND 100),
    CHECK (max_hours_before IS NULL OR max_hours_before > min_hours_before),
    -- BR11: ranges of the same trip_type must not overlap
    EXCLUDE USING gist (
        trip_type WITH =,
        int4range(min_hours_before, COALESCE(max_hours_before, 1000000), '[)') WITH &&
    )
);

CREATE TABLE refund (
    refund_id       BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    ticket_id       BIGINT NOT NULL REFERENCES ticket(ticket_id),
    penalty_percent INT    NOT NULL CHECK (penalty_percent BETWEEN 0 AND 100),
    refund_amount   NUMERIC(14,0) NOT NULL CHECK (refund_amount >= 0),
    destination     TEXT   NOT NULL CHECK (destination IN ('wallet','bank')),   -- BR12
    status          TEXT   NOT NULL DEFAULT 'pending'
                    CHECK (status IN ('pending','completed','failed')),
    created_at      TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE TABLE wallet_transaction (
    tx_id               BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    wallet_id           BIGINT NOT NULL REFERENCES wallet(wallet_id),
    tx_type             TEXT   NOT NULL CHECK (tx_type IN ('deposit','payment','refund')),
    amount              NUMERIC(14,0) NOT NULL CHECK (amount > 0),
    balance_after       NUMERIC(14,0) NOT NULL CHECK (balance_after >= 0),
    related_payment_id  BIGINT REFERENCES payment(payment_id),
    related_refund_id   BIGINT REFERENCES refund(refund_id),
    created_at          TIMESTAMPTZ NOT NULL DEFAULT now(),
    CHECK (related_payment_id IS NULL OR related_refund_id IS NULL)
);

-- =====================================================================
-- GROUP F, G, H: REVIEWS, SUPPORT, AUDIT
-- =====================================================================
CREATE TABLE review (
    review_id   BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    booking_id  BIGINT NOT NULL UNIQUE,                    -- BR13: one review per booking
    user_id     BIGINT NOT NULL,
    rating      INT    NOT NULL CHECK (rating BETWEEN 1 AND 5),
    comment     TEXT,
    created_at  TIMESTAMPTZ NOT NULL DEFAULT now(),
    FOREIGN KEY (booking_id, user_id) REFERENCES booking (booking_id, user_id)
);

CREATE TABLE support_case (
    case_id      BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    user_id      BIGINT NOT NULL REFERENCES app_user(user_id),
    booking_id   BIGINT REFERENCES booking(booking_id),
    assigned_to  BIGINT REFERENCES app_user(user_id),
    subject      TEXT   NOT NULL,
    status       TEXT   NOT NULL DEFAULT 'open'
                 CHECK (status IN ('open','in_progress','resolved','closed')),
    priority     TEXT   NOT NULL DEFAULT 'normal'
                 CHECK (priority IN ('low','normal','high','urgent')),
    created_at   TIMESTAMPTZ NOT NULL DEFAULT now(),
    updated_at   TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE TABLE support_message (
    message_id  BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    case_id     BIGINT NOT NULL REFERENCES support_case(case_id) ON DELETE CASCADE,
    sender_id   BIGINT NOT NULL REFERENCES app_user(user_id),
    body        TEXT   NOT NULL CHECK (length(body) > 0),
    sent_at     TIMESTAMPTZ NOT NULL DEFAULT now()
);

-- audit_log is partitioned by month (nothing references it, so partitioning
-- is safe here). Big transactional tables like booking/ticket are NOT
-- partitioned: their PK would have to include the partition key and every
-- FK pointing at them would need to carry it too.
CREATE TABLE audit_log (
    log_id      BIGINT GENERATED ALWAYS AS IDENTITY,
    table_name  TEXT   NOT NULL,
    record_id   BIGINT NOT NULL,
    action      TEXT   NOT NULL CHECK (action IN ('INSERT','UPDATE','DELETE')),
    old_data    JSONB,
    new_data    JSONB,
    actor_id    BIGINT,
    created_at  TIMESTAMPTZ NOT NULL DEFAULT now(),
    PRIMARY KEY (log_id, created_at)
) PARTITION BY RANGE (created_at);

CREATE TABLE audit_log_default PARTITION OF audit_log DEFAULT;
CREATE TABLE audit_log_2026_12 PARTITION OF audit_log
    FOR VALUES FROM ('2026-12-01') TO ('2027-01-01');
CREATE TABLE audit_log_2027_01 PARTITION OF audit_log
    FOR VALUES FROM ('2027-01-01') TO ('2027-02-01');

-- =====================================================================
-- INDEXES (beyond PK / UNIQUE)
-- =====================================================================
-- Search: "trips on route X departing in a date range"
CREATE INDEX ix_trip_route_departure ON trip (route_id, departure_time)
    WHERE status = 'scheduled';
CREATE INDEX ix_trip_vehicle        ON trip (vehicle_id, departure_time);
CREATE INDEX ix_route_destination   ON route (destination_station_id);
CREATE INDEX ix_station_city        ON station (city_id);
CREATE INDEX ix_vehicle_provider    ON vehicle (provider_id);
CREATE INDEX ix_trip_seat_class     ON trip_seat (seat_class_id);

CREATE INDEX ix_passenger_owner     ON passenger (owner_user_id);

CREATE INDEX ix_booking_user        ON booking (user_id, created_at DESC);
-- BR2: fast scan for expired holds
CREATE INDEX ix_booking_pending_exp ON booking (expires_at) WHERE status = 'pending';

CREATE INDEX ix_ticket_booking      ON ticket (booking_id);
CREATE INDEX ix_ticket_trip         ON ticket (trip_id) WHERE status IN ('reserved','issued');
CREATE INDEX ix_ticket_passenger    ON ticket (passenger_id);

CREATE INDEX ix_payment_booking     ON payment (booking_id);
CREATE INDEX ix_wallet_tx_wallet    ON wallet_transaction (wallet_id, created_at DESC);
CREATE INDEX ix_coupon_usage_cu     ON coupon_usage (coupon_id, user_id);
CREATE INDEX ix_refund_ticket       ON refund (ticket_id);
CREATE INDEX ix_review_user         ON review (user_id);

CREATE INDEX ix_case_user           ON support_case (user_id);
CREATE INDEX ix_case_assignee       ON support_case (assigned_to, status);
CREATE INDEX ix_case_booking        ON support_case (booking_id);
CREATE INDEX ix_msg_case            ON support_message (case_id, sent_at);

CREATE INDEX ix_audit_table_record  ON audit_log (table_name, record_id);

-- =====================================================================
-- updated_at TRIGGERS
-- =====================================================================
CREATE TRIGGER trg_app_user_upd   BEFORE UPDATE ON app_user
    FOR EACH ROW EXECUTE FUNCTION set_updated_at();
CREATE TRIGGER trg_passenger_upd  BEFORE UPDATE ON passenger
    FOR EACH ROW EXECUTE FUNCTION set_updated_at();
CREATE TRIGGER trg_trip_upd       BEFORE UPDATE ON trip
    FOR EACH ROW EXECUTE FUNCTION set_updated_at();
CREATE TRIGGER trg_booking_upd    BEFORE UPDATE ON booking
    FOR EACH ROW EXECUTE FUNCTION set_updated_at();
CREATE TRIGGER trg_ticket_upd     BEFORE UPDATE ON ticket
    FOR EACH ROW EXECUTE FUNCTION set_updated_at();
CREATE TRIGGER trg_wallet_upd     BEFORE UPDATE ON wallet
    FOR EACH ROW EXECUTE FUNCTION set_updated_at();
CREATE TRIGGER trg_case_upd       BEFORE UPDATE ON support_case
    FOR EACH ROW EXECUTE FUNCTION set_updated_at();

-- =====================================================================
-- REFERENCE DATA
-- =====================================================================
INSERT INTO role (name) VALUES ('customer'), ('support'), ('admin');

INSERT INTO seat_class (trip_type, name) VALUES
    ('flight','economy'), ('flight','business'),
    ('train','standard'), ('train','first_class'),
    ('bus','standard'),   ('bus','vip');

-- BR11: penalty by hours remaining before departure
--   >= 72h -> 10%   |   24..72h -> 30%   |   < 24h -> 50%
INSERT INTO cancellation_policy (trip_type, min_hours_before, max_hours_before, penalty_percent)
SELECT t, 72, NULL, 10 FROM unnest(ARRAY['flight','train','bus']) AS t
UNION ALL
SELECT t, 24, 72, 30   FROM unnest(ARRAY['flight','train','bus']) AS t
UNION ALL
SELECT t, 0, 24, 50    FROM unnest(ARRAY['flight','train','bus']) AS t;

COMMIT;
