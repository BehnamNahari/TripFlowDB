# Data Dictionary

> **Generated** from the live database by `scripts/make_docs.py`; descriptions come from `sql/comments.sql` (stored in the database as `COMMENT ON`). Do not edit by hand: change `comments.sql` and run `make docs`.

## Conventions

| Topic | Convention |
|---|---|
| Keys | Surrogate `BIGINT GENERATED ALWAYS AS IDENTITY` primary keys named `<table>_id`; join tables use composite keys. |
| Money | `NUMERIC(14,0)` in **Rial**. Never floating point. |
| Time | `TIMESTAMPTZ` (stored in UTC). Reports convert with `AT TIME ZONE 'Asia/Tehran'`. |
| Status columns | `TEXT` with a `CHECK ... IN (...)` list (easier to change than `ENUM`); the allowed values are listed below. |
| Deletion | Accounts are soft-deleted (`status`/`deleted_at`). Bookings, tickets, payments, refunds, wallets, ledger and audit rows can never be deleted. |
| Audit columns | `created_at`, `updated_at` (maintained by trigger) on the main tables. |
| Marks in diagrams | **bold** = primary key, *italic* = nullable column, `FK` foreign key, `UQ` unique. |
| Business rules | `BR1`..`BR13` are explained in `BUSINESS_RULES.md`. |

## Domains and tables

| Domain | Tables | What it covers |
|---|---|---|
| Identity & Access | `app_user`, `role`, `user_role`, `passenger`, `login_attempt` | Accounts, application roles, the saved-passenger list and the login lock-out log. Customers and staff share `app_user`; passengers are separate because a customer buys tickets for family and friends. |
| Geography & Providers | `city`, `station`, `provider`, `vehicle`, `route` | Where journeys start and end and who operates them. Routes are directed (A to B and B to A are two rows). A trip's operator is reached through its vehicle, never stored twice (3NF). |
| Trips & Inventory | `trip`, `flight_trip`, `train_trip`, `bus_trip`, `seat_class`, `trip_seat`, `trip_fare` | A generalization: `trip` is the supertype, `flight_trip`, `train_trip` and `bus_trip` the subtypes. The composite foreign key (trip_id, trip_type) makes the subtypes disjoint without a trigger. `trip_seat` holds every physical seat and deliberately has no status column: availability is derived from `ticket`. `trip_fare` is the price grid. |
| Booking & Tickets | `booking`, `ticket` | The heart of the system. A booking carries the 15-minute payment hold; a ticket is one passenger on one trip. A partial unique index guarantees a seat has at most one active ticket, and a composite foreign key guarantees the seat belongs to the ticket's trip. Infants have no seat (`trip_seat_id` is NULL). |
| Payments, Wallet & Discounts | `payment`, `wallet`, `wallet_transaction`, `coupon`, `coupon_usage`, `cancellation_policy`, `refund` | Money. A booking can have several payment attempts (wallet part + bank part). The wallet balance is backed by an append-only ledger. Cancellation penalties live in a data table, not in code. |
| Feedback & Support | `review`, `support_case`, `support_message` | One review per booking (only by its owner, only after the trip). Support cases are named `support_case` to avoid confusion with travel tickets. |
| Audit | `audit_log` | Append-only change history, range-partitioned by month. Filled by one generic trigger; passwords are never logged. |

Totals: **30 tables** (plus monthly partitions of `audit_log`), **4 views**, **1 materialized view**, **10 API functions**, **28 internal functions and trigger functions**.

## Identity & Access

Accounts, application roles, the saved-passenger list and the login lock-out log. Customers and staff share `app_user`; passengers are separate because a customer buys tickets for family and friends.

### `app_user`

A registered account, customer or staff. Accounts are never physically deleted: they are soft-deleted through status/deleted_at.

**Domain:** Identity & Access

| Column | Type | Null | Default | Key | Allowed values | Description |
|---|---|:-:|---|---|---|---|
| `user_id` | bigint | NOT NULL | identity | PK |  | Surrogate primary key. |
| `email` | text | NOT NULL |  |  |  | Login e-mail. Unique case-insensitively (index ux_app_user_email); stored in lower case by api.register_user. |
| `phone` | text | NOT NULL |  | UNIQUE |  | Mobile phone number. Unique. |
| `password_hash` | text | NOT NULL |  |  |  | bcrypt hash (pgcrypto crypt, cost 12). Plain text is never stored. No application role can read this column. |
| `first_name` | text | NOT NULL |  |  |  | Given name of the account holder. |
| `last_name` | text | NOT NULL |  |  |  | Family name of the account holder. |
| `status` | text | NOT NULL | 'active' |  | `active`, `suspended`, `deleted` | Account state: active, suspended or deleted. Only active users can log in or book. |
| `created_at` | timestamptz | NOT NULL | now() |  |  | Registration time (UTC). |
| `updated_at` | timestamptz | NOT NULL | now() |  |  | Time of the last change; maintained by trigger set_updated_at. |
| `deleted_at` | timestamptz | null |  |  |  | Soft-delete time. Set if and only if status = 'deleted' (CHECK constraint). |

**Constraints**

- `CHECK (status IN ('active', 'suspended', 'deleted'))`
- `CHECK (email ~* '^[^@\s]+@[^@\s]+\.[^@\s]+$')`
- `CHECK ((status = 'deleted') = (deleted_at IS NOT NULL))`

**Indexes** (besides primary / unique keys)

- `UNIQUE INDEX ux_app_user_email ON app_user USING btree (lower(email))`

**Triggers**

- `trg_app_user_defaults`: AFTER INSERT -> `trg_user_defaults()`
- `trg_app_user_upd`: BEFORE UPDATE -> `set_updated_at()`
- `trg_audit_app_user`: AFTER INSERT OR DELETE OR UPDATE -> `audit_row()`

**Access** (Row-Level Security: ENABLED)

| Role | Privileges | Rows visible |
|---|---|---|
| `app_api` | SELECT(user_id, email, phone, first_name, last_name, status, created_at), UPDATE(phone, first_name, last_name) | SELECT: `(user_id = app_uid())`; UPDATE: `(user_id = app_uid())` |
| `support_agent` | SELECT(user_id, email, phone, first_name, last_name, status, created_at) | SELECT: all rows |
| `analyst` | SELECT(user_id, status, created_at) | SELECT: all rows |
| `payment_gateway` | none | n/a |
| `scheduler` | none | n/a |
| `db_admin` | everything (member of the owner role) | all rows |

### `role`

Application-level authorization roles (customer, support, admin). Not to be confused with PostgreSQL database roles.

**Domain:** Identity & Access

| Column | Type | Null | Default | Key | Allowed values | Description |
|---|---|:-:|---|---|---|---|
| `role_id` | bigint | NOT NULL | identity | PK |  | Surrogate primary key. |
| `name` | text | NOT NULL |  | UNIQUE |  | Role name. Unique. |

**Access** (Row-Level Security: not used)

| Role | Privileges | Rows visible |
|---|---|---|
| `app_api` | none | n/a |
| `support_agent` | none | n/a |
| `analyst` | none | n/a |
| `payment_gateway` | none | n/a |
| `scheduler` | none | n/a |
| `db_admin` | everything (member of the owner role) | all rows |

### `user_role`

Many-to-many link between accounts and application roles.

**Domain:** Identity & Access

| Column | Type | Null | Default | Key | Allowed values | Description |
|---|---|:-:|---|---|---|---|
| `user_id` | bigint | NOT NULL |  | PK; FK -> app_user(user_id) |  | The account. Part of the composite primary key. |
| `role_id` | bigint | NOT NULL |  | PK; FK -> role(role_id) |  | The role granted to the account. Part of the composite primary key. |

**Composite primary key:** (user_id, role_id)

**Foreign-key delete rules**

- `user_id` -> `app_user`: ON DELETE CASCADE
- `role_id` -> `role`: ON DELETE RESTRICT

**Access** (Row-Level Security: not used)

| Role | Privileges | Rows visible |
|---|---|---|
| `app_api` | none | n/a |
| `support_agent` | none | n/a |
| `analyst` | none | n/a |
| `payment_gateway` | none | n/a |
| `scheduler` | none | n/a |
| `db_admin` | everything (member of the owner role) | all rows |

### `passenger`

A person a customer can buy tickets for (the saved-passenger list). Separate from app_user because customers buy tickets for family and friends.

**Domain:** Identity & Access

| Column | Type | Null | Default | Key | Allowed values | Description |
|---|---|:-:|---|---|---|---|
| `passenger_id` | bigint | NOT NULL | identity | PK |  | Surrogate primary key. |
| `owner_user_id` | bigint | NOT NULL |  | FK -> app_user(user_id) |  | The customer who saved this passenger. Row-Level Security limits customers to their own passengers. |
| `first_name` | text | NOT NULL |  |  |  | Passenger given name as printed on the ticket. |
| `last_name` | text | NOT NULL |  |  |  | Passenger family name as printed on the ticket. |
| `national_id` | text | null |  |  |  | 10-digit Iranian national code. NULL for foreign travellers. Sensitive: staff see it only masked (v_passenger_masked). |
| `passport_no` | text | null |  |  |  | Passport number for foreign travellers. Sensitive. At least one of national_id / passport_no is required. |
| `birth_date` | date | NOT NULL |  |  |  | Date of birth. Used to derive the passenger category (infant, child, adult) on the travel date. |
| `gender` | text | NOT NULL |  |  | `male`, `female` | male or female. |
| `nationality` | text | NOT NULL | 'IR' |  |  | Nationality code, default IR. |
| `created_at` | timestamptz | NOT NULL | now() |  |  | Time the passenger was saved. |
| `updated_at` | timestamptz | NOT NULL | now() |  |  | Time of the last change; maintained by trigger. |

**Constraints**

- `UNIQUE (owner_user_id, national_id)`
- `UNIQUE (owner_user_id, passport_no)`
- `CHECK (birth_date <= CURRENT_DATE)`
- `CHECK (gender IN ('male', 'female'))`
- `CHECK ((national_id IS NOT NULL) OR (passport_no IS NOT NULL))`

**Foreign-key delete rules**

- `owner_user_id` -> `app_user`: ON DELETE NO ACTION

**Indexes** (besides primary / unique keys)

- `INDEX ix_passenger_owner ON passenger USING btree (owner_user_id)`

**Triggers**

- `trg_passenger_upd`: BEFORE UPDATE -> `set_updated_at()`

**Access** (Row-Level Security: ENABLED)

| Role | Privileges | Rows visible |
|---|---|---|
| `app_api` | SELECT, INSERT, UPDATE, DELETE | ALL: `(owner_user_id = app_uid())` |
| `support_agent` | none | n/a |
| `analyst` | none | n/a |
| `payment_gateway` | none | n/a |
| `scheduler` | none | n/a |
| `db_admin` | everything (member of the owner role) | all rows |

### `login_attempt`

Log of login attempts used for brute-force lock-out (5 failures in 15 minutes lock the account). Written only by api.login.

**Domain:** Identity & Access

| Column | Type | Null | Default | Key | Allowed values | Description |
|---|---|:-:|---|---|---|---|
| `attempt_id` | bigint | NOT NULL | identity | PK |  | Surrogate primary key. |
| `email` | text | NOT NULL |  |  |  | E-mail that was tried, lower-cased. Kept even when no such account exists. |
| `user_id` | bigint | null |  |  |  | Matched account; filled only for successful logins. |
| `success` | boolean | NOT NULL |  |  |  | TRUE if the password was correct. |
| `attempted_at` | timestamptz | NOT NULL | now() |  |  | Time of the attempt. |

**Indexes** (besides primary / unique keys)

- `INDEX ix_login_attempt ON login_attempt USING btree (email, attempted_at DESC)`

**Access** (Row-Level Security: not used)

| Role | Privileges | Rows visible |
|---|---|---|
| `app_api` | none | n/a |
| `support_agent` | none | n/a |
| `analyst` | none | n/a |
| `payment_gateway` | none | n/a |
| `scheduler` | none | n/a |
| `db_admin` | everything (member of the owner role) | all rows |

## Geography & Providers

Where journeys start and end and who operates them. Routes are directed (A to B and B to A are two rows). A trip's operator is reached through its vehicle, never stored twice (3NF).

### `city`

A city served by at least one station.

**Domain:** Geography & Providers

| Column | Type | Null | Default | Key | Allowed values | Description |
|---|---|:-:|---|---|---|---|
| `city_id` | bigint | NOT NULL | identity | PK |  | Surrogate primary key. |
| `name_fa` | text | NOT NULL |  |  |  | Persian name. |
| `name_en` | text | null |  |  |  | English name. |
| `province` | text | NOT NULL |  |  |  | Province (ostan) the city belongs to. |

**Constraints**

- `UNIQUE (name_fa, province)`

**Access** (Row-Level Security: not used)

| Role | Privileges | Rows visible |
|---|---|---|
| `app_api` | SELECT | all |
| `support_agent` | SELECT | all |
| `analyst` | SELECT | all |
| `payment_gateway` | none | n/a |
| `scheduler` | none | n/a |
| `db_admin` | everything (member of the owner role) | all rows |

### `station`

A place where journeys start or end: airport, train station or bus terminal.

**Domain:** Geography & Providers

| Column | Type | Null | Default | Key | Allowed values | Description |
|---|---|:-:|---|---|---|---|
| `station_id` | bigint | NOT NULL | identity | PK |  | Surrogate primary key. |
| `city_id` | bigint | NOT NULL |  | FK -> city(city_id) |  | City the station is in. |
| `station_type` | text | NOT NULL |  |  | `airport`, `train_station`, `bus_terminal` | airport, train_station or bus_terminal. |
| `name` | text | NOT NULL |  |  |  | Display name of the station. |
| `code` | text | null |  | UNIQUE |  | Unique short code: IATA-style for airports, RT-/BT- prefixed for train stations / bus terminals. |

**Constraints**

- `CHECK (station_type IN ('airport', 'train_station', 'bus_terminal'))`

**Foreign-key delete rules**

- `city_id` -> `city`: ON DELETE NO ACTION

**Indexes** (besides primary / unique keys)

- `INDEX ix_station_city ON station USING btree (city_id)`

**Access** (Row-Level Security: not used)

| Role | Privileges | Rows visible |
|---|---|---|
| `app_api` | SELECT | all |
| `support_agent` | SELECT | all |
| `analyst` | SELECT | all |
| `payment_gateway` | none | n/a |
| `scheduler` | none | n/a |
| `db_admin` | everything (member of the owner role) | all rows |

### `provider`

A transport operator (airline, railway company or bus company).

**Domain:** Geography & Providers

| Column | Type | Null | Default | Key | Allowed values | Description |
|---|---|:-:|---|---|---|---|
| `provider_id` | bigint | NOT NULL | identity | PK |  | Surrogate primary key. |
| `name` | text | NOT NULL |  | UNIQUE |  | Operator name. Unique. |
| `provider_type` | text | NOT NULL |  |  | `airline`, `rail`, `bus_company` | airline, rail or bus_company. |
| `phone` | text | null |  |  |  | Contact phone. |
| `email` | text | null |  |  |  | Contact e-mail. |
| `is_active` | boolean | NOT NULL | true |  |  | FALSE hides the operator from new sales. |

**Constraints**

- `CHECK (provider_type IN ('airline', 'rail', 'bus_company'))`

**Access** (Row-Level Security: not used)

| Role | Privileges | Rows visible |
|---|---|---|
| `app_api` | SELECT | all |
| `support_agent` | SELECT | all |
| `analyst` | SELECT | all |
| `payment_gateway` | none | n/a |
| `scheduler` | none | n/a |
| `db_admin` | everything (member of the owner role) | all rows |

### `vehicle`

A physical aeroplane, train or bus owned by a provider.

**Domain:** Geography & Providers

| Column | Type | Null | Default | Key | Allowed values | Description |
|---|---|:-:|---|---|---|---|
| `vehicle_id` | bigint | NOT NULL | identity | PK |  | Surrogate primary key. |
| `provider_id` | bigint | NOT NULL |  | FK -> provider(provider_id) |  | Operator that owns the vehicle. A trip's provider is derived through its vehicle (no provider_id on trip: 3NF). |
| `vehicle_type` | text | NOT NULL |  |  | `airplane`, `train`, `bus` | airplane, train or bus. |
| `model` | text | null |  |  |  | Model description. |
| `registration_code` | text | NOT NULL |  | UNIQUE |  | Unique registration / fleet number. |
| `capacity` | integer | NOT NULL |  |  |  | Number of passenger seats. Every trip of this vehicle has exactly this many trip_seat rows (BR4). |

**Constraints**

- `CHECK (vehicle_type IN ('airplane', 'train', 'bus'))`
- `CHECK (capacity > 0)`

**Foreign-key delete rules**

- `provider_id` -> `provider`: ON DELETE NO ACTION

**Indexes** (besides primary / unique keys)

- `INDEX ix_vehicle_provider ON vehicle USING btree (provider_id)`

**Access** (Row-Level Security: not used)

| Role | Privileges | Rows visible |
|---|---|---|
| `app_api` | SELECT | all |
| `support_agent` | SELECT | all |
| `analyst` | SELECT | all |
| `payment_gateway` | none | n/a |
| `scheduler` | none | n/a |
| `db_admin` | everything (member of the owner role) | all rows |

### `route`

A directed connection between two stations of the same kind (A to B and B to A are two routes).

**Domain:** Geography & Providers

| Column | Type | Null | Default | Key | Allowed values | Description |
|---|---|:-:|---|---|---|---|
| `route_id` | bigint | NOT NULL | identity | PK |  | Surrogate primary key. |
| `origin_station_id` | bigint | NOT NULL |  | FK -> station(station_id) |  | Departure station. |
| `destination_station_id` | bigint | NOT NULL |  | FK -> station(station_id) |  | Arrival station. Must differ from the origin. |
| `distance_km` | integer | null |  |  |  | Approximate distance in kilometres. |

**Constraints**

- `UNIQUE (origin_station_id, destination_station_id)`
- `CHECK (distance_km > 0)`
- `CHECK (origin_station_id <> destination_station_id)`

**Foreign-key delete rules**

- `origin_station_id` -> `station`: ON DELETE NO ACTION
- `destination_station_id` -> `station`: ON DELETE NO ACTION

**Indexes** (besides primary / unique keys)

- `INDEX ix_route_destination ON route USING btree (destination_station_id)`

**Access** (Row-Level Security: not used)

| Role | Privileges | Rows visible |
|---|---|---|
| `app_api` | SELECT | all |
| `support_agent` | SELECT | all |
| `analyst` | SELECT | all |
| `payment_gateway` | none | n/a |
| `scheduler` | none | n/a |
| `db_admin` | everything (member of the owner role) | all rows |

## Trips & Inventory

A generalization: `trip` is the supertype, `flight_trip`, `train_trip` and `bus_trip` the subtypes. The composite foreign key (trip_id, trip_type) makes the subtypes disjoint without a trigger. `trip_seat` holds every physical seat and deliberately has no status column: availability is derived from `ticket`. `trip_fare` is the price grid.

### `trip`

Supertype of the generalization: one scheduled run of a vehicle along a route. Exactly one of flight_trip, train_trip, bus_trip describes it (disjoint and total).

**Domain:** Trips & Inventory

| Column | Type | Null | Default | Key | Allowed values | Description |
|---|---|:-:|---|---|---|---|
| `trip_id` | bigint | NOT NULL | identity | PK |  | Surrogate primary key. |
| `trip_type` | text | NOT NULL |  |  | `flight`, `train`, `bus` | Discriminator: flight, train or bus. With trip_id it forms the target of the composite foreign keys of the subtype tables. |
| `vehicle_id` | bigint | NOT NULL |  | FK -> vehicle(vehicle_id) |  | Vehicle that makes the trip. |
| `route_id` | bigint | NOT NULL |  | FK -> route(route_id) |  | Route travelled. |
| `departure_time` | timestamptz | NOT NULL |  |  |  | Departure instant (timestamptz). |
| `arrival_time` | timestamptz | NOT NULL |  |  |  | Arrival instant. Must be later than departure_time. |
| `status` | text | NOT NULL | 'scheduled' |  | `scheduled`, `cancelled`, `departed`, `completed` | scheduled, cancelled, departed or completed. |
| `created_at` | timestamptz | NOT NULL | now() |  |  | Time the trip was published. |
| `updated_at` | timestamptz | NOT NULL | now() |  |  | Time of the last change; maintained by trigger. |

**Constraints**

- `UNIQUE (trip_id, trip_type)`
- `CHECK (trip_type IN ('flight', 'train', 'bus'))`
- `CHECK (status IN ('scheduled', 'cancelled', 'departed', 'completed'))`
- `CHECK (arrival_time > departure_time)`

**Foreign-key delete rules**

- `vehicle_id` -> `vehicle`: ON DELETE NO ACTION
- `route_id` -> `route`: ON DELETE NO ACTION

**Indexes** (besides primary / unique keys)

- `INDEX ix_trip_route_departure ON trip USING btree (route_id, departure_time) WHERE (status = 'scheduled'::text)`
- `INDEX ix_trip_vehicle ON trip USING btree (vehicle_id, departure_time)`

**Triggers**

- `ctrg_trip_subtype`: AFTER INSERT OR UPDATE OF trip_type (deferred constraint trigger) -> `trg_trip_subtype_check()`
- `trg_audit_trip`: AFTER INSERT OR DELETE OR UPDATE -> `audit_row()`
- `trg_trip_upd`: BEFORE UPDATE -> `set_updated_at()`

**Access** (Row-Level Security: not used)

| Role | Privileges | Rows visible |
|---|---|---|
| `app_api` | SELECT | all |
| `support_agent` | SELECT | all |
| `analyst` | SELECT | all |
| `payment_gateway` | none | n/a |
| `scheduler` | none | n/a |
| `db_admin` | everything (member of the owner role) | all rows |

### `flight_trip`

Subtype of trip: attributes only flights have.

**Domain:** Trips & Inventory

| Column | Type | Null | Default | Key | Allowed values | Description |
|---|---|:-:|---|---|---|---|
| `trip_id` | bigint | NOT NULL |  | PK; composite FK -> trip(trip_id, trip_type) |  | Primary key and foreign key to trip. |
| `trip_type` | text | NOT NULL | 'flight' | composite FK -> trip(trip_id, trip_type) |  | Always 'flight'. Together with trip_id it guarantees a trip cannot be both a flight and a train. |
| `flight_number` | text | NOT NULL |  |  |  | Airline flight number, e.g. W5123. |
| `terminal` | text | null |  |  |  | Departure terminal. |
| `baggage_allowance_kg` | integer | null |  |  |  | Free baggage per passenger in kilograms. |

**Constraints**

- `FOREIGN KEY (trip_id, trip_type) -> trip(trip_id, trip_type) ON DELETE CASCADE`
- `CHECK (trip_type = 'flight')`
- `CHECK (baggage_allowance_kg >= 0)`

**Triggers**

- `ctrg_flight_subtype`: AFTER DELETE (deferred constraint trigger) -> `trg_trip_subtype_check()`

**Access** (Row-Level Security: not used)

| Role | Privileges | Rows visible |
|---|---|---|
| `app_api` | SELECT | all |
| `support_agent` | SELECT | all |
| `analyst` | SELECT | all |
| `payment_gateway` | none | n/a |
| `scheduler` | none | n/a |
| `db_admin` | everything (member of the owner role) | all rows |

### `train_trip`

Subtype of trip: attributes only train services have.

**Domain:** Trips & Inventory

| Column | Type | Null | Default | Key | Allowed values | Description |
|---|---|:-:|---|---|---|---|
| `trip_id` | bigint | NOT NULL |  | PK; composite FK -> trip(trip_id, trip_type) |  | Primary key and foreign key to trip. |
| `trip_type` | text | NOT NULL | 'train' | composite FK -> trip(trip_id, trip_type) |  | Always 'train'. |
| `train_number` | text | NOT NULL |  |  |  | Train service number. |
| `has_meal` | boolean | NOT NULL | false |  |  | TRUE if a meal is served. |
| `compartment_type` | text | null |  |  |  | Free-text description of the compartment layout. |

**Constraints**

- `FOREIGN KEY (trip_id, trip_type) -> trip(trip_id, trip_type) ON DELETE CASCADE`
- `CHECK (trip_type = 'train')`

**Triggers**

- `ctrg_train_subtype`: AFTER DELETE (deferred constraint trigger) -> `trg_trip_subtype_check()`

**Access** (Row-Level Security: not used)

| Role | Privileges | Rows visible |
|---|---|---|
| `app_api` | SELECT | all |
| `support_agent` | SELECT | all |
| `analyst` | SELECT | all |
| `payment_gateway` | none | n/a |
| `scheduler` | none | n/a |
| `db_admin` | everything (member of the owner role) | all rows |

### `bus_trip`

Subtype of trip: attributes only bus services have.

**Domain:** Trips & Inventory

| Column | Type | Null | Default | Key | Allowed values | Description |
|---|---|:-:|---|---|---|---|
| `trip_id` | bigint | NOT NULL |  | PK; composite FK -> trip(trip_id, trip_type) |  | Primary key and foreign key to trip. |
| `trip_type` | text | NOT NULL | 'bus' | composite FK -> trip(trip_id, trip_type) |  | Always 'bus'. |
| `bus_class` | text | NOT NULL |  |  | `standard`, `vip`, `sleeper` | standard, vip or sleeper. |
| `has_wc` | boolean | NOT NULL | false |  |  | TRUE if the bus has a toilet. |
| `has_wifi` | boolean | NOT NULL | false |  |  | TRUE if the bus has Wi-Fi. |

**Constraints**

- `FOREIGN KEY (trip_id, trip_type) -> trip(trip_id, trip_type) ON DELETE CASCADE`
- `CHECK (trip_type = 'bus')`
- `CHECK (bus_class IN ('standard', 'vip', 'sleeper'))`

**Triggers**

- `ctrg_bus_subtype`: AFTER DELETE (deferred constraint trigger) -> `trg_trip_subtype_check()`

**Access** (Row-Level Security: not used)

| Role | Privileges | Rows visible |
|---|---|---|
| `app_api` | SELECT | all |
| `support_agent` | SELECT | all |
| `analyst` | SELECT | all |
| `payment_gateway` | none | n/a |
| `scheduler` | none | n/a |
| `db_admin` | everything (member of the owner role) | all rows |

### `seat_class`

Lookup of seat/fare classes per kind of trip (economy, business, standard, first_class, vip).

**Domain:** Trips & Inventory

| Column | Type | Null | Default | Key | Allowed values | Description |
|---|---|:-:|---|---|---|---|
| `seat_class_id` | bigint | NOT NULL | identity | PK |  | Surrogate primary key. |
| `trip_type` | text | NOT NULL |  |  | `flight`, `train`, `bus` | Kind of trip the class belongs to. |
| `name` | text | NOT NULL |  |  |  | Class name. Unique per trip_type. |

**Constraints**

- `UNIQUE (trip_type, name)`
- `CHECK (trip_type IN ('flight', 'train', 'bus'))`

**Access** (Row-Level Security: not used)

| Role | Privileges | Rows visible |
|---|---|---|
| `app_api` | SELECT | all |
| `support_agent` | SELECT | all |
| `analyst` | SELECT | all |
| `payment_gateway` | none | n/a |
| `scheduler` | none | n/a |
| `db_admin` | everything (member of the owner role) | all rows |

### `trip_seat`

One physical seat of one trip. It has no status column on purpose: availability is derived from ticket (single source of truth).

**Domain:** Trips & Inventory

| Column | Type | Null | Default | Key | Allowed values | Description |
|---|---|:-:|---|---|---|---|
| `trip_seat_id` | bigint | NOT NULL | identity | PK |  | Surrogate primary key. |
| `trip_id` | bigint | NOT NULL |  | FK -> trip(trip_id) |  | Trip the seat belongs to. |
| `seat_class_id` | bigint | NOT NULL |  | FK -> seat_class(seat_class_id) |  | Class of the seat. |
| `seat_number` | text | NOT NULL |  |  |  | Seat label, unique within the trip (e.g. 12A, 3-17, 25). |

**Constraints**

- `UNIQUE (trip_id, seat_number)`
- `UNIQUE (trip_seat_id, trip_id)`

**Foreign-key delete rules**

- `trip_id` -> `trip`: ON DELETE CASCADE
- `seat_class_id` -> `seat_class`: ON DELETE NO ACTION

**Indexes** (besides primary / unique keys)

- `INDEX ix_trip_seat_class ON trip_seat USING btree (seat_class_id)`

**Triggers**

- `trg_trip_seat_capacity`: BEFORE INSERT -> `trg_trip_seat_capacity()`

**Access** (Row-Level Security: not used)

| Role | Privileges | Rows visible |
|---|---|---|
| `app_api` | SELECT | all |
| `support_agent` | SELECT | all |
| `analyst` | SELECT | all |
| `payment_gateway` | none | n/a |
| `scheduler` | none | n/a |
| `db_admin` | everything (member of the owner role) | all rows |

### `trip_fare`

Price of one seat of a class on a trip for a passenger category.

**Domain:** Trips & Inventory

| Column | Type | Null | Default | Key | Allowed values | Description |
|---|---|:-:|---|---|---|---|
| `trip_id` | bigint | NOT NULL |  | PK; FK -> trip(trip_id) |  | Trip. Part of the primary key. |
| `seat_class_id` | bigint | NOT NULL |  | PK; FK -> seat_class(seat_class_id) |  | Seat class. Part of the primary key. |
| `passenger_category` | text | NOT NULL |  | PK | `adult`, `child`, `infant` | adult, child or infant. Part of the primary key. |
| `price` | numeric(14,0) | NOT NULL |  |  |  | Price in Rial (NUMERIC, never floating point). |

**Composite primary key:** (trip_id, seat_class_id, passenger_category)

**Constraints**

- `CHECK (passenger_category IN ('adult', 'child', 'infant'))`
- `CHECK (price >= (0))`

**Foreign-key delete rules**

- `trip_id` -> `trip`: ON DELETE CASCADE
- `seat_class_id` -> `seat_class`: ON DELETE NO ACTION

**Access** (Row-Level Security: not used)

| Role | Privileges | Rows visible |
|---|---|---|
| `app_api` | SELECT | all |
| `support_agent` | SELECT | all |
| `analyst` | SELECT | all |
| `payment_gateway` | none | n/a |
| `scheduler` | none | n/a |
| `db_admin` | everything (member of the owner role) | all rows |

## Booking & Tickets

The heart of the system. A booking carries the 15-minute payment hold; a ticket is one passenger on one trip. A partial unique index guarantees a seat has at most one active ticket, and a composite foreign key guarantees the seat belongs to the ticket's trip. Infants have no seat (`trip_seat_id` is NULL).

### `booking`

A reservation made by one customer for one or more passengers. Starts pending with a 15-minute payment hold.

**Domain:** Booking & Tickets

| Column | Type | Null | Default | Key | Allowed values | Description |
|---|---|:-:|---|---|---|---|
| `booking_id` | bigint | NOT NULL | identity | PK |  | Surrogate primary key. |
| `user_id` | bigint | NOT NULL |  | FK -> app_user(user_id) |  | Customer who owns the booking. |
| `status` | text | NOT NULL | 'pending' |  | `pending`, `confirmed`, `expired`, `cancelled` | pending (awaiting payment), confirmed, expired (hold ran out) or cancelled. |
| `expires_at` | timestamptz | null |  |  |  | End of the payment hold (BR2). Required while pending, cleared on confirmation. |
| `subtotal` | numeric(14,0) | NOT NULL |  |  |  | Sum of the ticket prices in Rial. |
| `discount_amount` | numeric(14,0) | NOT NULL | 0 |  |  | Coupon discount in Rial (0 if none). |
| `total_amount` | numeric(14,0) | NOT NULL |  |  |  | Amount to pay. CHECK: total_amount = subtotal - discount_amount. |
| `created_at` | timestamptz | NOT NULL | now() |  |  | Time the booking was created. |
| `updated_at` | timestamptz | NOT NULL | now() |  |  | Time of the last change; maintained by trigger. |

**Constraints**

- `UNIQUE (booking_id, user_id)`
- `CHECK (status IN ('pending', 'confirmed', 'expired', 'cancelled'))`
- `CHECK (subtotal >= (0))`
- `CHECK (discount_amount >= (0))`
- `CHECK (total_amount >= (0))`
- `CHECK (discount_amount <= subtotal)`
- `CHECK (total_amount = (subtotal - discount_amount))`
- `CHECK ((status <> 'pending') OR (expires_at IS NOT NULL))`

**Foreign-key delete rules**

- `user_id` -> `app_user`: ON DELETE NO ACTION

**Indexes** (besides primary / unique keys)

- `INDEX brin_booking_created ON booking USING brin (created_at)`
- `INDEX ix_booking_pending_exp ON booking USING btree (expires_at) WHERE (status = 'pending'::text)`
- `INDEX ix_booking_user ON booking USING btree (user_id, created_at DESC)`

**Triggers**

- `trg_audit_booking`: AFTER INSERT OR DELETE OR UPDATE -> `audit_row()`
- `trg_booking_upd`: BEFORE UPDATE -> `set_updated_at()`
- `trg_no_delete`: BEFORE DELETE -> `trg_no_hard_delete()`

**Access** (Row-Level Security: ENABLED)

| Role | Privileges | Rows visible |
|---|---|---|
| `app_api` | SELECT | SELECT: `(user_id = app_uid())` |
| `support_agent` | SELECT | SELECT: all rows |
| `analyst` | SELECT | SELECT: all rows |
| `payment_gateway` | none | n/a |
| `scheduler` | none | n/a |
| `db_admin` | everything (member of the owner role) | all rows |

### `ticket`

One passenger travelling on one trip. A partial unique index (ux_ticket_active_seat) allows at most one active ticket per seat (BR1).

**Domain:** Booking & Tickets

| Column | Type | Null | Default | Key | Allowed values | Description |
|---|---|:-:|---|---|---|---|
| `ticket_id` | bigint | NOT NULL | identity | PK |  | Surrogate primary key. |
| `booking_id` | bigint | NOT NULL |  | FK -> booking(booking_id) |  | Booking the ticket belongs to (a passenger appears once per booking). |
| `passenger_id` | bigint | NOT NULL |  | FK -> passenger(passenger_id) |  | Who travels. |
| `trip_id` | bigint | NOT NULL |  | FK -> trip(trip_id); composite FK -> trip_seat(trip_seat_id, trip_id) |  | Trip travelled (denormalized from the seat so infants without a seat still know their trip). |
| `trip_seat_id` | bigint | null |  | composite FK -> trip_seat(trip_seat_id, trip_id) |  | Assigned seat. NULL exactly for infants (BR5). A composite foreign key guarantees the seat belongs to trip_id. |
| `seat_class_id` | bigint | NOT NULL |  | FK -> seat_class(seat_class_id) |  | Class bought; must match the class of the seat. |
| `passenger_category` | text | NOT NULL |  |  | `adult`, `child`, `infant` | adult, child or infant on the travel date (derived from birth date by passenger_category_at). |
| `price_paid` | numeric(14,0) | NOT NULL |  |  |  | Price frozen at booking time (BR7). Deliberate denormalization: later fare changes never alter old tickets. |
| `ticket_number` | text | null |  | UNIQUE |  | Unique ticket number (TK + 10 digits), assigned when the ticket is issued. |
| `status` | text | NOT NULL | 'reserved' |  | `reserved`, `issued`, `cancelled`, `refunded` | reserved (awaiting payment), issued, cancelled or refunded. |
| `created_at` | timestamptz | NOT NULL | now() |  |  | Time the ticket row was created. |
| `updated_at` | timestamptz | NOT NULL | now() |  |  | Time of the last change; maintained by trigger. |

**Constraints**

- `UNIQUE (booking_id, passenger_id)`
- `FOREIGN KEY (trip_seat_id, trip_id) -> trip_seat(trip_seat_id, trip_id) ON DELETE NO ACTION`
- `CHECK (passenger_category IN ('adult', 'child', 'infant'))`
- `CHECK (price_paid >= (0))`
- `CHECK (status IN ('reserved', 'issued', 'cancelled', 'refunded'))`
- `CHECK ((passenger_category = 'infant') = (trip_seat_id IS NULL))`
- `CHECK (((status = 'issued') = (ticket_number IS NOT NULL)) OR (status IN ('cancelled', 'refunded')))`

**Foreign-key delete rules**

- `booking_id` -> `booking`: ON DELETE NO ACTION
- `passenger_id` -> `passenger`: ON DELETE NO ACTION
- `trip_id` -> `trip`: ON DELETE NO ACTION
- `seat_class_id` -> `seat_class`: ON DELETE NO ACTION

**Indexes** (besides primary / unique keys)

- `INDEX brin_ticket_created ON ticket USING brin (created_at)`
- `INDEX ix_ticket_booking ON ticket USING btree (booking_id)`
- `INDEX ix_ticket_passenger ON ticket USING btree (passenger_id)`
- `INDEX ix_ticket_trip ON ticket USING btree (trip_id) WHERE (status = ANY (ARRAY['reserved'::text, 'issued'::text]))`
- `UNIQUE INDEX ux_ticket_active_seat ON ticket USING btree (trip_seat_id) WHERE ((status = ANY (ARRAY['reserved'::text, 'issued'::text])) AND (trip_seat_id IS NOT NULL))`

**Triggers**

- `trg_audit_ticket`: AFTER INSERT OR DELETE OR UPDATE -> `audit_row()`
- `trg_no_delete`: BEFORE DELETE -> `trg_no_hard_delete()`
- `trg_ticket_rules`: BEFORE INSERT -> `trg_ticket_rules()`
- `trg_ticket_upd`: BEFORE UPDATE -> `set_updated_at()`

**Access** (Row-Level Security: ENABLED)

| Role | Privileges | Rows visible |
|---|---|---|
| `app_api` | SELECT | SELECT: `(EXISTS ( SELECT 1 FROM booking b WHERE (b.booking_id = ticket.booking_id)))` |
| `support_agent` | SELECT | SELECT: all rows |
| `analyst` | SELECT | SELECT: all rows |
| `payment_gateway` | none | n/a |
| `scheduler` | none | n/a |
| `db_admin` | everything (member of the owner role) | all rows |

## Payments, Wallet & Discounts

Money. A booking can have several payment attempts (wallet part + bank part). The wallet balance is backed by an append-only ledger. Cancellation penalties live in a data table, not in code.

### `payment`

One payment attempt against a booking. A booking can have several (wallet part plus gateway part, or retries).

**Domain:** Payments, Wallet & Discounts

| Column | Type | Null | Default | Key | Allowed values | Description |
|---|---|:-:|---|---|---|---|
| `payment_id` | bigint | NOT NULL | identity | PK |  | Surrogate primary key. |
| `booking_id` | bigint | NOT NULL |  | FK -> booking(booking_id) |  | Booking being paid. |
| `method` | text | NOT NULL |  |  | `gateway`, `wallet` | gateway (bank) or wallet. |
| `amount` | numeric(14,0) | NOT NULL |  |  |  | Amount in Rial, greater than zero. |
| `status` | text | NOT NULL | 'initiated' |  | `initiated`, `success`, `failed` | initiated (waiting for the bank), success or failed. |
| `gateway_ref` | text | null |  |  |  | Bank reference number. Mandatory for successful gateway payments. |
| `paid_at` | timestamptz | null |  |  |  | Time the payment succeeded. Required when status = 'success'. |
| `created_at` | timestamptz | NOT NULL | now() |  |  | Time the attempt was created. |

**Constraints**

- `CHECK (method IN ('gateway', 'wallet'))`
- `CHECK (amount > (0))`
- `CHECK (status IN ('initiated', 'success', 'failed'))`
- `CHECK ((status <> 'success') OR (paid_at IS NOT NULL))`
- `CHECK ((method <> 'gateway') OR (status <> 'success') OR (gateway_ref IS NOT NULL))`

**Foreign-key delete rules**

- `booking_id` -> `booking`: ON DELETE NO ACTION

**Indexes** (besides primary / unique keys)

- `INDEX brin_payment_created ON payment USING brin (created_at)`
- `INDEX ix_payment_booking ON payment USING btree (booking_id)`

**Triggers**

- `trg_audit_payment`: AFTER INSERT OR DELETE OR UPDATE -> `audit_row()`
- `trg_no_delete`: BEFORE DELETE -> `trg_no_hard_delete()`

**Access** (Row-Level Security: ENABLED)

| Role | Privileges | Rows visible |
|---|---|---|
| `app_api` | SELECT | SELECT: `(EXISTS ( SELECT 1 FROM booking b WHERE (b.booking_id = payment.booking_id)))` |
| `support_agent` | SELECT | SELECT: all rows |
| `analyst` | SELECT(payment_id, booking_id, method, amount, status, paid_at, created_at) | SELECT: all rows |
| `payment_gateway` | none | n/a |
| `scheduler` | none | n/a |
| `db_admin` | everything (member of the owner role) | all rows |

### `wallet`

The prepaid balance of a user (exactly one per user).

**Domain:** Payments, Wallet & Discounts

| Column | Type | Null | Default | Key | Allowed values | Description |
|---|---|:-:|---|---|---|---|
| `wallet_id` | bigint | NOT NULL | identity | PK |  | Surrogate primary key. |
| `user_id` | bigint | NOT NULL |  | FK -> app_user(user_id); UNIQUE |  | Owner. Unique, so the relationship is one to one. |
| `balance` | numeric(14,0) | NOT NULL | 0 |  |  | Current balance in Rial. CHECK balance >= 0 (BR10). Changes only through wallet_apply(); a guard trigger blocks direct updates. |
| `updated_at` | timestamptz | NOT NULL | now() |  |  | Time of the last balance change. |

**Constraints**

- `CHECK (balance >= (0))`

**Foreign-key delete rules**

- `user_id` -> `app_user`: ON DELETE NO ACTION

**Triggers**

- `trg_audit_wallet`: AFTER UPDATE -> `audit_row()`
- `trg_wallet_guard`: BEFORE DELETE OR UPDATE -> `trg_wallet_guard()`
- `trg_wallet_upd`: BEFORE UPDATE -> `set_updated_at()`

**Access** (Row-Level Security: ENABLED)

| Role | Privileges | Rows visible |
|---|---|---|
| `app_api` | SELECT | SELECT: `(user_id = app_uid())` |
| `support_agent` | SELECT | SELECT: all rows |
| `analyst` | none | n/a |
| `payment_gateway` | none | n/a |
| `scheduler` | none | n/a |
| `db_admin` | everything (member of the owner role) | all rows |

### `wallet_transaction`

Append-only ledger of every wallet movement. Rows can never be updated or deleted.

**Domain:** Payments, Wallet & Discounts

| Column | Type | Null | Default | Key | Allowed values | Description |
|---|---|:-:|---|---|---|---|
| `tx_id` | bigint | NOT NULL | identity | PK |  | Surrogate primary key; its order is the order of the ledger inside a wallet. |
| `wallet_id` | bigint | NOT NULL |  | FK -> wallet(wallet_id) |  | Wallet affected. |
| `tx_type` | text | NOT NULL |  |  | `deposit`, `payment`, `refund` | deposit and refund add money, payment subtracts it. |
| `amount` | numeric(14,0) | NOT NULL |  |  |  | Always positive; the direction comes from tx_type. |
| `balance_after` | numeric(14,0) | NOT NULL |  |  |  | Wallet balance after this movement; lets the ledger be audited as a chain. |
| `related_payment_id` | bigint | null |  | FK -> payment(payment_id) |  | Payment that caused the movement, if any. |
| `related_refund_id` | bigint | null |  | FK -> refund(refund_id) |  | Refund that caused the movement, if any. At most one of the two related ids is set. |
| `created_at` | timestamptz | NOT NULL | now() |  |  | Time of the movement. |

**Constraints**

- `CHECK (tx_type IN ('deposit', 'payment', 'refund'))`
- `CHECK (amount > (0))`
- `CHECK (balance_after >= (0))`
- `CHECK ((related_payment_id IS NULL) OR (related_refund_id IS NULL))`

**Foreign-key delete rules**

- `wallet_id` -> `wallet`: ON DELETE NO ACTION
- `related_payment_id` -> `payment`: ON DELETE NO ACTION
- `related_refund_id` -> `refund`: ON DELETE NO ACTION

**Indexes** (besides primary / unique keys)

- `INDEX ix_wallet_tx_wallet ON wallet_transaction USING btree (wallet_id, created_at DESC)`

**Triggers**

- `trg_ledger_append_only`: BEFORE DELETE OR UPDATE -> `trg_append_only()`

**Access** (Row-Level Security: ENABLED)

| Role | Privileges | Rows visible |
|---|---|---|
| `app_api` | SELECT | SELECT: `(EXISTS ( SELECT 1 FROM wallet w WHERE (w.wallet_id = wallet_transaction.wallet_id)))` |
| `support_agent` | SELECT | SELECT: all rows |
| `analyst` | SELECT | SELECT: all rows |
| `payment_gateway` | none | n/a |
| `scheduler` | none | n/a |
| `db_admin` | everything (member of the owner role) | all rows |

### `coupon`

A discount code and its rules.

**Domain:** Payments, Wallet & Discounts

| Column | Type | Null | Default | Key | Allowed values | Description |
|---|---|:-:|---|---|---|---|
| `coupon_id` | bigint | NOT NULL | identity | PK |  | Surrogate primary key. |
| `code` | text | NOT NULL |  | UNIQUE |  | Code the customer types. Unique. |
| `discount_type` | text | NOT NULL |  |  | `percent`, `fixed` | percent or fixed. |
| `discount_value` | numeric(14,0) | NOT NULL |  |  |  | Percentage (1-100) or a fixed amount in Rial. |
| `max_discount` | numeric(14,0) | null |  |  |  | Upper limit of a percentage discount in Rial. NULL = no limit. |
| `min_purchase` | numeric(14,0) | NOT NULL | 0 |  |  | Minimum booking subtotal in Rial. |
| `valid_from` | timestamptz | NOT NULL |  |  |  | Start of validity. |
| `valid_to` | timestamptz | NOT NULL |  |  |  | End of validity. |
| `max_total_uses` | integer | null |  |  |  | Total number of uses allowed. NULL = unlimited. |
| `per_user_limit` | integer | NOT NULL | 1 |  |  | Uses allowed per user (BR9). |
| `is_active` | boolean | NOT NULL | true |  |  | FALSE disables the coupon immediately. |

**Constraints**

- `CHECK (max_total_uses > 0)`
- `CHECK (per_user_limit > 0)`
- `CHECK (discount_type IN ('percent', 'fixed'))`
- `CHECK (discount_value > (0))`
- `CHECK (max_discount > (0))`
- `CHECK (min_purchase >= (0))`
- `CHECK (valid_to > valid_from)`
- `CHECK ((discount_type <> 'percent') OR (discount_value <= (100)))`

**Triggers**

- `trg_audit_coupon`: AFTER INSERT OR DELETE OR UPDATE -> `audit_row()`

**Access** (Row-Level Security: not used)

| Role | Privileges | Rows visible |
|---|---|---|
| `app_api` | none | n/a |
| `support_agent` | none | n/a |
| `analyst` | SELECT | all |
| `payment_gateway` | none | n/a |
| `scheduler` | none | n/a |
| `db_admin` | everything (member of the owner role) | all rows |

### `coupon_usage`

Records that a coupon was applied to a booking. A composite foreign key proves the booking belongs to the same user.

**Domain:** Payments, Wallet & Discounts

| Column | Type | Null | Default | Key | Allowed values | Description |
|---|---|:-:|---|---|---|---|
| `usage_id` | bigint | NOT NULL | identity | PK |  | Surrogate primary key. |
| `coupon_id` | bigint | NOT NULL |  | FK -> coupon(coupon_id) |  | Coupon used. |
| `user_id` | bigint | NOT NULL |  | FK -> app_user(user_id); composite FK -> booking(booking_id, user_id) |  | User who used it. |
| `booking_id` | bigint | NOT NULL |  | composite FK -> booking(booking_id, user_id); UNIQUE |  | Booking it was applied to. Unique: one coupon per booking. |
| `used_at` | timestamptz | NOT NULL | now() |  |  | Time of use. |

**Constraints**

- `FOREIGN KEY (booking_id, user_id) -> booking(booking_id, user_id) ON DELETE NO ACTION`

**Foreign-key delete rules**

- `coupon_id` -> `coupon`: ON DELETE NO ACTION
- `user_id` -> `app_user`: ON DELETE NO ACTION

**Indexes** (besides primary / unique keys)

- `INDEX ix_coupon_usage_cu ON coupon_usage USING btree (coupon_id, user_id)`

**Access** (Row-Level Security: ENABLED)

| Role | Privileges | Rows visible |
|---|---|---|
| `app_api` | SELECT | SELECT: `(user_id = app_uid())` |
| `support_agent` | SELECT | SELECT: all rows |
| `analyst` | SELECT | SELECT: all rows |
| `payment_gateway` | none | n/a |
| `scheduler` | none | n/a |
| `db_admin` | everything (member of the owner role) | all rows |

### `cancellation_policy`

Cancellation penalty by hours left before departure, stored as data so it can change without code changes (BR11).

**Domain:** Payments, Wallet & Discounts

| Column | Type | Null | Default | Key | Allowed values | Description |
|---|---|:-:|---|---|---|---|
| `policy_id` | bigint | NOT NULL | identity | PK |  | Surrogate primary key. |
| `trip_type` | text | NOT NULL |  |  | `flight`, `train`, `bus` | Kind of trip the rule applies to. |
| `min_hours_before` | integer | NOT NULL |  |  |  | Lower bound (inclusive) of hours left before departure. |
| `max_hours_before` | integer | null |  |  |  | Upper bound (exclusive). NULL = open ended. An EXCLUDE constraint forbids overlapping ranges per trip_type. |
| `penalty_percent` | integer | NOT NULL |  |  |  | Share of the paid amount kept as penalty, 0-100. |

**Constraints**

- `CHECK (trip_type IN ('flight', 'train', 'bus'))`
- `CHECK (min_hours_before >= 0)`
- `CHECK ((penalty_percent >= 0) AND (penalty_percent <= 100))`
- `CHECK ((max_hours_before IS NULL) OR (max_hours_before > min_hours_before))`
- `EXCLUDE USING gist (trip_type WITH =, int4range(min_hours_before, COALESCE(max_hours_before, 1000000), '[)') WITH &&)`

**Access** (Row-Level Security: not used)

| Role | Privileges | Rows visible |
|---|---|---|
| `app_api` | SELECT | all |
| `support_agent` | SELECT | all |
| `analyst` | SELECT | all |
| `payment_gateway` | none | n/a |
| `scheduler` | none | n/a |
| `db_admin` | everything (member of the owner role) | all rows |

### `refund`

Money returned for a cancelled ticket.

**Domain:** Payments, Wallet & Discounts

| Column | Type | Null | Default | Key | Allowed values | Description |
|---|---|:-:|---|---|---|---|
| `refund_id` | bigint | NOT NULL | identity | PK |  | Surrogate primary key. |
| `ticket_id` | bigint | NOT NULL |  | FK -> ticket(ticket_id) |  | Ticket cancelled. |
| `penalty_percent` | integer | NOT NULL |  |  |  | Penalty applied, taken from cancellation_policy. |
| `refund_amount` | numeric(14,0) | NOT NULL |  |  |  | Amount returned in Rial: share of the amount really paid for this ticket (coupon discount shared proportionally) times (100 - penalty)%. |
| `destination` | text | NOT NULL |  |  | `wallet`, `bank` | wallet (instant) or bank (pending until processed). |
| `status` | text | NOT NULL | 'pending' |  | `pending`, `completed`, `failed` | pending, completed or failed. |
| `created_at` | timestamptz | NOT NULL | now() |  |  | Time of the cancellation. |

**Constraints**

- `CHECK ((penalty_percent >= 0) AND (penalty_percent <= 100))`
- `CHECK (refund_amount >= (0))`
- `CHECK (destination IN ('wallet', 'bank'))`
- `CHECK (status IN ('pending', 'completed', 'failed'))`

**Foreign-key delete rules**

- `ticket_id` -> `ticket`: ON DELETE NO ACTION

**Indexes** (besides primary / unique keys)

- `INDEX brin_refund_created ON refund USING brin (created_at)`
- `INDEX ix_refund_ticket ON refund USING btree (ticket_id)`

**Triggers**

- `trg_audit_refund`: AFTER INSERT OR DELETE OR UPDATE -> `audit_row()`
- `trg_no_delete`: BEFORE DELETE -> `trg_no_hard_delete()`

**Access** (Row-Level Security: ENABLED)

| Role | Privileges | Rows visible |
|---|---|---|
| `app_api` | SELECT | SELECT: `(EXISTS ( SELECT 1 FROM ticket t WHERE (t.ticket_id = refund.ticket_id)))` |
| `support_agent` | SELECT | SELECT: all rows |
| `analyst` | SELECT | SELECT: all rows |
| `payment_gateway` | none | n/a |
| `scheduler` | none | n/a |
| `db_admin` | everything (member of the owner role) | all rows |

## Feedback & Support

One review per booking (only by its owner, only after the trip). Support cases are named `support_case` to avoid confusion with travel tickets.

### `review`

A customer's rating of a completed trip. One per booking (BR13).

**Domain:** Feedback & Support

| Column | Type | Null | Default | Key | Allowed values | Description |
|---|---|:-:|---|---|---|---|
| `review_id` | bigint | NOT NULL | identity | PK |  | Surrogate primary key. |
| `booking_id` | bigint | NOT NULL |  | composite FK -> booking(booking_id, user_id); UNIQUE |  | Reviewed booking. Unique. |
| `user_id` | bigint | NOT NULL |  | composite FK -> booking(booking_id, user_id) |  | Author. A composite foreign key guarantees it is the booking owner. |
| `rating` | integer | NOT NULL |  |  |  | Integer 1-5. |
| `comment` | text | null |  |  |  | Optional free text. |
| `created_at` | timestamptz | NOT NULL | now() |  |  | Time of the review. |

**Constraints**

- `FOREIGN KEY (booking_id, user_id) -> booking(booking_id, user_id) ON DELETE NO ACTION`
- `CHECK ((rating >= 1) AND (rating <= 5))`

**Indexes** (besides primary / unique keys)

- `INDEX ix_review_user ON review USING btree (user_id)`

**Triggers**

- `trg_review_rules`: BEFORE INSERT -> `trg_review_rules()`

**Access** (Row-Level Security: ENABLED)

| Role | Privileges | Rows visible |
|---|---|---|
| `app_api` | SELECT, INSERT(booking_id, user_id, rating, comment) | SELECT: all rows; INSERT: `(user_id = app_uid())` |
| `support_agent` | SELECT | SELECT: all rows |
| `analyst` | SELECT | SELECT: all rows |
| `payment_gateway` | none | n/a |
| `scheduler` | none | n/a |
| `db_admin` | everything (member of the owner role) | all rows |

### `support_case`

A support ticket opened by a customer. Named support_case to avoid confusion with a travel ticket.

**Domain:** Feedback & Support

| Column | Type | Null | Default | Key | Allowed values | Description |
|---|---|:-:|---|---|---|---|
| `case_id` | bigint | NOT NULL | identity | PK |  | Surrogate primary key. |
| `user_id` | bigint | NOT NULL |  | FK -> app_user(user_id) |  | Customer who opened it. |
| `booking_id` | bigint | null |  | FK -> booking(booking_id) |  | Related booking, if any. |
| `assigned_to` | bigint | null |  | FK -> app_user(user_id) |  | Staff user handling the case. |
| `subject` | text | NOT NULL |  |  |  | Short subject line. |
| `status` | text | NOT NULL | 'open' |  | `open`, `in_progress`, `resolved`, `closed` | open, in_progress, resolved or closed. |
| `priority` | text | NOT NULL | 'normal' |  | `low`, `normal`, `high`, `urgent` | low, normal, high or urgent. |
| `created_at` | timestamptz | NOT NULL | now() |  |  | Time opened. |
| `updated_at` | timestamptz | NOT NULL | now() |  |  | Time of the last change. |

**Constraints**

- `CHECK (status IN ('open', 'in_progress', 'resolved', 'closed'))`
- `CHECK (priority IN ('low', 'normal', 'high', 'urgent'))`

**Foreign-key delete rules**

- `user_id` -> `app_user`: ON DELETE NO ACTION
- `booking_id` -> `booking`: ON DELETE NO ACTION
- `assigned_to` -> `app_user`: ON DELETE NO ACTION

**Indexes** (besides primary / unique keys)

- `INDEX ix_case_assignee ON support_case USING btree (assigned_to, status)`
- `INDEX ix_case_booking ON support_case USING btree (booking_id)`
- `INDEX ix_case_user ON support_case USING btree (user_id)`

**Triggers**

- `trg_case_upd`: BEFORE UPDATE -> `set_updated_at()`

**Access** (Row-Level Security: ENABLED)

| Role | Privileges | Rows visible |
|---|---|---|
| `app_api` | SELECT, INSERT(user_id, booking_id, subject) | SELECT: `(user_id = app_uid())`; INSERT: `((user_id = app_uid()) AND ((booking_id IS NULL) OR (EXISTS ( SELECT 1 FROM booking b WHERE (b.booking_id = support_case.booking_id)))))` |
| `support_agent` | SELECT, UPDATE(assigned_to, status, priority) | SELECT: all rows; UPDATE: all rows |
| `analyst` | SELECT(case_id, user_id, booking_id, subject, status, priority, created_at) | SELECT: all rows |
| `payment_gateway` | none | n/a |
| `scheduler` | none | n/a |
| `db_admin` | everything (member of the owner role) | all rows |

### `support_message`

One message in a support case conversation.

**Domain:** Feedback & Support

| Column | Type | Null | Default | Key | Allowed values | Description |
|---|---|:-:|---|---|---|---|
| `message_id` | bigint | NOT NULL | identity | PK |  | Surrogate primary key. |
| `case_id` | bigint | NOT NULL |  | FK -> support_case(case_id) |  | Case the message belongs to. |
| `sender_id` | bigint | NOT NULL |  | FK -> app_user(user_id) |  | Customer or staff user who wrote it. |
| `body` | text | NOT NULL |  |  |  | Message text. |
| `sent_at` | timestamptz | NOT NULL | now() |  |  | Time sent. |

**Constraints**

- `CHECK (length(body) > 0)`

**Foreign-key delete rules**

- `case_id` -> `support_case`: ON DELETE CASCADE
- `sender_id` -> `app_user`: ON DELETE NO ACTION

**Indexes** (besides primary / unique keys)

- `INDEX ix_msg_case ON support_message USING btree (case_id, sent_at)`

**Access** (Row-Level Security: ENABLED)

| Role | Privileges | Rows visible |
|---|---|---|
| `app_api` | SELECT, INSERT(case_id, sender_id, body) | SELECT: `(EXISTS ( SELECT 1 FROM support_case c WHERE (c.case_id = support_message.case_id)))`; INSERT: `((sender_id = app_uid()) AND (EXISTS ( SELECT 1 FROM support_case c WHERE (c.case_id = support_message.case_id))))` |
| `support_agent` | SELECT, INSERT(case_id, sender_id, body) | SELECT: all rows; INSERT: `(sender_id = app_uid())` |
| `analyst` | none | n/a |
| `payment_gateway` | none | n/a |
| `scheduler` | none | n/a |
| `db_admin` | everything (member of the owner role) | all rows |

## Audit

Append-only change history, range-partitioned by month. Filled by one generic trigger; passwords are never logged.

### `audit_log`

Append-only change history, partitioned by month on created_at. Filled by trigger audit_row on core tables; password_hash is never logged. Rows cannot be updated or deleted.

**Domain:** Audit

| Column | Type | Null | Default | Key | Allowed values | Description |
|---|---|:-:|---|---|---|---|
| `log_id` | bigint | NOT NULL | identity | PK |  | Identity value; with created_at it forms the primary key (partition key must be part of it). |
| `table_name` | text | NOT NULL |  |  |  | Table that changed. |
| `record_id` | bigint | NOT NULL |  |  |  | Primary-key value of the changed row. |
| `action` | text | NOT NULL |  |  | `INSERT`, `UPDATE`, `DELETE` | INSERT, UPDATE or DELETE. |
| `old_data` | jsonb | null |  |  |  | Row image before the change (JSONB). |
| `new_data` | jsonb | null |  |  |  | Row image after the change (JSONB). |
| `actor_id` | bigint | null |  |  |  | User on whose behalf the change was made (session setting app.user_id), if known. |
| `created_at` | timestamptz | NOT NULL | now() | PK |  | Time of the change. Partition key. |

**Composite primary key:** (log_id, created_at)

**Constraints**

- `CHECK (action IN ('INSERT', 'UPDATE', 'DELETE'))`

**Indexes** (besides primary / unique keys)

- `INDEX ix_audit_table_record ON ONLY audit_log USING btree (table_name, record_id)`

**Triggers**

- `trg_audit_append_only`: BEFORE DELETE OR UPDATE -> `trg_append_only()`

**Access** (Row-Level Security: not used)

| Role | Privileges | Rows visible |
|---|---|---|
| `app_api` | none | n/a |
| `support_agent` | none | n/a |
| `analyst` | none | n/a |
| `payment_gateway` | none | n/a |
| `scheduler` | none | n/a |
| `db_admin` | everything (member of the owner role) | all rows |

## Views and materialized view

### `v_trip_availability`

Seat counts per trip and class, derived from trip_seat and active tickets. Aggregates every trip: for a few trips use upcoming_trip_availability().

| Column | Type | Null | Default | Key | Allowed values | Description |
|---|---|:-:|---|---|---|---|
| `trip_id` | bigint | null |  |  |  | Trip. |
| `seat_class_id` | bigint | null |  |  |  | Seat class. |
| `total_seats` | bigint | null |  |  |  | Seats that exist. |
| `taken_seats` | bigint | null |  |  |  | Seats held by a reserved or issued ticket. |
| `available_seats` | bigint | null |  |  |  | total_seats - taken_seats. |

**Access** (Row-Level Security: not used)

| Role | Privileges | Rows visible |
|---|---|---|
| `app_api` | SELECT | all |
| `support_agent` | SELECT | all |
| `analyst` | SELECT | all |
| `payment_gateway` | none | n/a |
| `scheduler` | none | n/a |
| `db_admin` | everything (member of the owner role) | all rows |

### `v_booking_funnel`

One-row conversion funnel over all bookings.

| Column | Type | Null | Default | Key | Allowed values | Description |
|---|---|:-:|---|---|---|---|
| `created` | bigint | null |  |  |  | All bookings. |
| `paid` | bigint | null |  |  |  | Bookings with a successful payment. |
| `travelled` | bigint | null |  |  |  | Bookings with an issued ticket on a trip that already arrived. |
| `reviewed` | bigint | null |  |  |  | Bookings with a review. |

**Access** (Row-Level Security: not used)

| Role | Privileges | Rows visible |
|---|---|---|
| `app_api` | none | n/a |
| `support_agent` | none | n/a |
| `analyst` | SELECT | all |
| `payment_gateway` | none | n/a |
| `scheduler` | none | n/a |
| `db_admin` | everything (member of the owner role) | all rows |

### `v_passenger_masked`

Passenger data with national id and passport masked (first 3 + ***** + last 2). The only passenger view for support staff.

| Column | Type | Null | Default | Key | Allowed values | Description |
|---|---|:-:|---|---|---|---|
| `passenger_id` | bigint | null |  |  |  | Passenger. |
| `owner_user_id` | bigint | null |  |  |  | Customer who saved the passenger. |
| `first_name` | text | null |  |  |  | Given name. |
| `last_name` | text | null |  |  |  | Family name. |
| `national_id_masked` | text | null |  |  |  | Masked national code. |
| `passport_masked` | text | null |  |  |  | Masked passport number. |
| `birth_date` | date | null |  |  |  | Date of birth. |
| `gender` | text | null |  |  |  | male or female. |
| `nationality` | text | null |  |  |  | Nationality code. |

**Access** (Row-Level Security: not used)

| Role | Privileges | Rows visible |
|---|---|---|
| `app_api` | none | n/a |
| `support_agent` | SELECT | all |
| `analyst` | none | n/a |
| `payment_gateway` | none | n/a |
| `scheduler` | none | n/a |
| `db_admin` | everything (member of the owner role) | all rows |

### `v_passenger_anonymous`

Passenger data without any personal identifier (age band only). The only passenger view for analysts.

| Column | Type | Null | Default | Key | Allowed values | Description |
|---|---|:-:|---|---|---|---|
| `passenger_id` | bigint | null |  |  |  | Passenger. |
| `owner_user_id` | bigint | null |  |  |  | Pseudonymous owner id. |
| `age_band` | text | null |  |  |  | under 12, 12-29, 30-49 or 50+. |
| `gender` | text | null |  |  |  | male or female. |
| `nationality` | text | null |  |  |  | Nationality code. |

**Access** (Row-Level Security: not used)

| Role | Privileges | Rows visible |
|---|---|---|
| `app_api` | none | n/a |
| `support_agent` | none | n/a |
| `analyst` | SELECT | all |
| `payment_gateway` | none | n/a |
| `scheduler` | none | n/a |
| `db_admin` | everything (member of the owner role) | all rows |

### `mv_daily_sales`

Materialized view: issued tickets and revenue per booking day and trip type. Refresh with refresh_sales_report(); stale until then.

| Column | Type | Null | Default | Key | Allowed values | Description |
|---|---|:-:|---|---|---|---|
| `sale_date` | date | null |  |  |  | Booking day (Asia/Tehran). |
| `trip_type` | text | null |  |  |  | flight, train or bus. |
| `tickets` | bigint | null |  |  |  | Number of issued tickets. |
| `gross_amount` | numeric | null |  |  |  | Sum of price_paid in Rial. |

**Indexes** (besides primary / unique keys)

- `UNIQUE INDEX ux_mv_daily_sales ON mv_daily_sales USING btree (sale_date, trip_type)`

**Access** (Row-Level Security: not used)

| Role | Privileges | Rows visible |
|---|---|---|
| `app_api` | none | n/a |
| `support_agent` | none | n/a |
| `analyst` | SELECT | all |
| `payment_gateway` | none | n/a |
| `scheduler` | none | n/a |
| `db_admin` | everything (member of the owner role) | all rows |

## Function reference

Application roles call only the `api` schema. The `public` functions are the core logic and are executable by owners / machine roles only. **Definer** = runs with the owner's rights and pins its `search_path`.

### API functions (schema `api`): the only door for the application

| Function | Returns | Definer | Executable by | Description |
|---|---|:-:|---|---|
| `api.actor()` | `bigint` | yes | db_admin | Returns the id of the logged-in user from the session setting app.user_id; raises NO_ACTOR if it is missing or the user is not active. |
| `api.apply_coupon(p_booking_id bigint, p_code text)` | `numeric` | yes | app_api, db_admin | Customer door: applies a coupon to one of the caller's pending bookings. Returns the discount. |
| `api.cancel_pending_booking(p_booking_id bigint)` | `void` | yes | app_api, db_admin | Customer door: cancels an unpaid booking of the caller and frees its seats. |
| `api.cancel_ticket(p_ticket_id bigint, p_destination text)` | `bigint` | yes | app_api, db_admin | Customer door: cancels an issued ticket of the caller and refunds it to the wallet or the bank. Returns refund_id. |
| `api.create_booking(p_trip_id bigint, p_items jsonb)` | `bigint` | yes | app_api, db_admin | Customer door: creates a pending booking for the caller on a trip. Items are a JSON array of {passenger_id, seat_class_id, seat_number?}. Returns booking_id. |
| `api.login(p_email text, p_password text)` | `bigint` | yes | app_api, db_admin | Checks credentials with lock-out (5 failures in 15 minutes). Returns user_id or NULL; raises ACCOUNT_LOCKED. |
| `api.pay_booking(p_booking_id bigint, p_wallet_amount numeric)` | `bigint` | yes | app_api, db_admin | Customer door: pays a booking from the wallet (amount given) and/or the gateway (the rest). Returns the gateway payment_id, or NULL when the wallet covered everything. |
| `api.register_user(p_email text, p_phone text, p_password text, p_first text, p_last text)` | `bigint` | yes | app_api, db_admin | Creates an account with a bcrypt-hashed password; wallet and customer role are created by trigger. Raises WEAK_PASSWORD or EMAIL_OR_PHONE_TAKEN. |
| `api.search_trips(p_from_city bigint, p_to_city bigint, p_date date, p_type text, p_min_seats integer)` | `TABLE(trip_id bigint, trip_type text, provider text, departure_time timestamp with time zone, arrival_time timestamp with time zone, from_station text, to_station text, min_adult_price numeric, available_seats bigint)` | yes | app_api, support_agent, db_admin | Public search: scheduled trips between two cities on a date with the lowest adult price and free seats. |
| `api.staff_cancel_ticket(p_ticket_id bigint, p_destination text)` | `bigint` | yes | support_agent, db_admin | Support door: cancels a customer's ticket on their behalf; allowed only for support/admin users. |

### Core logic and jobs (schema `public`)

| Function | Returns | Definer | Executable by | Description |
|---|---|:-:|---|---|
| `public.app_uid()` | `bigint` |  | app_api, support_agent, analyst, db_admin | Returns app.user_id as a bigint (NULL if unset); used by the RLS policies. |
| `public.apply_coupon(p_user_id bigint, p_booking_id bigint, p_code text)` | `numeric` |  | db_admin | Core logic: validates and applies a coupon (BR8, BR9). Not callable by application roles; use api.apply_coupon. |
| `public.cancel_pending_booking(p_user_id bigint, p_booking_id bigint)` | `void` |  | db_admin | Core logic: cancels a pending booking of a user. Use api.cancel_pending_booking. |
| `public.cancel_ticket(p_actor_id bigint, p_ticket_id bigint, p_destination text)` | `bigint` |  | db_admin | Core logic: penalty by hours left (BR11), proportional coupon share, refund to wallet or bank (BR12). Use api.cancel_ticket. |
| `public.check_wallet_integrity()` | `TABLE(wallet_id bigint, balance numeric, ledger_balance numeric)` | yes | scheduler, db_admin | Reconciliation: returns every wallet whose balance differs from its ledger. Must return zero rows. |
| `public.confirm_gateway_payment(p_payment_id bigint, p_gateway_ref text, p_success boolean)` | `boolean` | yes | payment_gateway, db_admin | Bank callback: confirms or fails a gateway payment; confirms the booking when fully paid; late payments are credited to the wallet. |
| `public.create_booking(p_user_id bigint, p_trip_id bigint, p_items jsonb)` | `bigint` |  | db_admin | Core logic: seat selection with row locks (BR1), fares by age category (BR5), 15-minute hold (BR2), max 9 passengers (BR6). Use api.create_booking. |
| `public.expire_pending_bookings()` | `integer` | yes | scheduler, db_admin | Job: expires pending bookings whose hold ran out, frees seats and returns collected money to the wallet. Returns the number expired. |
| `public.finalize_booking(p_booking_id bigint)` | `void` |  | db_admin | Internal: marks a fully paid booking confirmed and issues its tickets. |
| `public.get_penalty_percent(p_trip_id bigint, p_at timestamp with time zone)` | `integer` |  | db_admin | Returns the cancellation penalty for a trip at a given moment from cancellation_policy; raises TRIP_DEPARTED after departure. |
| `public.passenger_category_at(p_birth date, p_on date)` | `text` |  | db_admin | Passenger category on a date: infant (< 2 completed years), child (< 12) or adult. |
| `public.pay_booking(p_user_id bigint, p_booking_id bigint, p_wallet_amount numeric)` | `bigint` |  | db_admin | Core logic of payment: wallet part now, remainder as an initiated gateway payment. Use api.pay_booking. |
| `public.refresh_sales_report()` | `void` | yes | scheduler, db_admin | Refreshes mv_daily_sales without blocking readers. |
| `public.release_booking(p_booking_id bigint, p_new_status text)` | `void` |  | db_admin | Internal: closes a pending booking, frees seats and returns collected money to the wallet. |
| `public.search_trips(p_from_city bigint, p_to_city bigint, p_date date, p_type text, p_min_seats integer)` | `TABLE(trip_id bigint, trip_type text, provider text, departure_time timestamp with time zone, arrival_time timestamp with time zone, from_station text, to_station text, min_adult_price numeric, available_seats bigint)` |  | db_admin | Core search function behind api.search_trips. |
| `public.upcoming_trip_availability(p_from timestamp with time zone, p_to timestamp with time zone)` | `TABLE(trip_id bigint, trip_type text, departure_time timestamp with time zone, route_id bigint, total_seats bigint, available_seats bigint)` |  | db_admin | Seat availability for trips departing in a time window; counts seats only of those trips (much faster than v_trip_availability for a join). |
| `public.wallet_apply(p_user_id bigint, p_type text, p_amount numeric, p_payment_id bigint, p_refund_id bigint)` | `numeric` |  | db_admin | The ONLY function that changes a wallet balance; appends the ledger row. Raises INSUFFICIENT_WALLET_BALANCE. |
| `public.wallet_deposit(p_user_id bigint, p_amount numeric)` | `numeric` | yes | payment_gateway, db_admin | Credits a wallet (top-up confirmed by the bank). Callable by payment_gateway only. |

### Trigger functions

| Function | Returns | Definer | Executable by | Description |
|---|---|:-:|---|---|
| `public.audit_row()` | `trigger` | yes | db_admin | Generic audit trigger: writes old/new row images (without password_hash) to audit_log. |
| `public.set_updated_at()` | `trigger` |  | db_admin | Trigger function: sets updated_at to now(). |
| `public.trg_append_only()` | `trigger` |  | db_admin | Trigger function: rejects UPDATE/DELETE (ledger, audit log). |
| `public.trg_no_hard_delete()` | `trigger` |  | db_admin | Trigger function: rejects DELETE on booking, ticket, payment, refund. |
| `public.trg_review_rules()` | `trigger` |  | db_admin | Trigger function: a review needs a confirmed booking whose trip is completed (BR13). |
| `public.trg_ticket_rules()` | `trigger` |  | db_admin | Trigger function: trip must be open (BR3), class must match, at most 9 active tickets per booking (BR6). |
| `public.trg_trip_seat_capacity()` | `trigger` |  | db_admin | Trigger function: number of seats of a trip cannot exceed vehicle capacity (BR4). |
| `public.trg_trip_subtype_check()` | `trigger` |  | db_admin | Deferred constraint trigger: every trip must have its matching subtype row (total generalization). |
| `public.trg_user_defaults()` | `trigger` |  | db_admin | Trigger function: creates the wallet and the customer role for every new user. |
| `public.trg_wallet_guard()` | `trigger` |  | db_admin | Trigger function: wallet balance may change only inside wallet_apply(); wallets are never deleted. |
