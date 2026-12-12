# Online Ticketing Database (PostgreSQL)

A production-style relational database for an online travel-ticket service in the spirit of alibaba.ir:
**flights, trains and buses** with search, seat selection, a 15-minute payment hold, wallet and bank payments,
coupons, cancellation with penalty and refund, reviews, a support desk and management reports.

The goal is a design online travel-ticket service database: every business rule is enforced inside the database, concurrency is
proven with parallel sessions, access is locked down with roles and Row-Level Security, and everything is covered by automated tests.

![Domain overview](docs/erd/erd_overview.png)

## Highlights

| | |
|---|---|
| **30 tables**, 5 views/materialized views, 38 functions | normalized to BCNF; every deliberate denormalization is documented and guarded |
| **Business rules in the database** | 13 numbered rules (BR1..BR13) implemented with constraints, triggers and PL/pgSQL, each with a test |
| **Concurrency-safe booking** | row locks + `SKIP LOCKED` + a partial unique index; proven with 12 and 25 simultaneous sessions |
| **Security** | 7 least-privilege roles, Row-Level Security on 12 tables, column privileges, masked views, bcrypt, login lock-out, immutable ledger and audit log |
| **Performance work** | 28 analytical queries, 11 measured before/after experiments, plans included |
| **Verified** | 29 data-integrity rules, 50 business-rule tests, 86 security tests, concurrency tests, a backup-and-restore drill |
| **Self-documenting** | the data dictionary lives in the database (`COMMENT ON`) and the ERD is generated from it |

## Scope

Implemented: flights, trains, buses; accounts, saved passengers, wallet, coupons, reviews, support, audit; security; backup drill.
**Not implemented:** hotels, villas, tours, insurance, visas (a design sketch for hotels is in [docs/DESIGN.md](docs/DESIGN.md)), round-trip itineraries, a real bank gateway, a web UI.
The data is synthetic.

---

## Quick start

### What you need

| Requirement | Notes |
|---|---|
| PostgreSQL **14 or newer** | verified in this environment on **18.6**; the *contrib* extensions `btree_gist` and `pgcrypto` must be installed (they are in every standard installer and in the official Docker image) |
| A PostgreSQL **superuser** | e.g. `postgres` |
| `psql`, `createdb` on your PATH | on Windows: add `C:\Program Files\PostgreSQL\18\bin` to PATH |
| Python 3.10+ | verified here with Python 3.11.0; used by the demo-data generator, security test, benchmarks and documentation generator |
| `pip install "psycopg[binary]" faker` | |
| Graphviz (`dot`) | only if you want to regenerate the ERD images (`make docs`) |

This run was on Windows 11 Pro (build 26200), PostgreSQL 18.6 and Python 3.11.0. CPU and memory details were not recorded.

### Option A: one command (Linux, macOS, WSL, Git Bash)

```bash
export PGUSER=postgres PGPASSWORD=your_password PGHOST=localhost    # skip what you do not need
bash scripts/setup.sh ticketing --with-data      # or: make data
```

This creates the database, loads the five SQL files in the right order, generates the demo data (about 86 seconds in the verified Windows run; timing varies by machine)
and runs the 29 integrity checks. Use `bash scripts/setup.sh ticketing` (or `make setup`) for an empty database.

*On Linux you can also make yourself a superuser once:* `sudo -u postgres createuser -s "$USER"`, then no variables are needed.

### Option B: step by step (works on every system, including Windows)

```bash
createdb -U postgres ticketing
psql -U postgres -d ticketing -v ON_ERROR_STOP=1 -f sql/schema.sql      # 1. tables, constraints, indexes, reference data
psql -U postgres -d ticketing -v ON_ERROR_STOP=1 -f sql/logic.sql       # 2. triggers, functions, views (the business rules)
psql -U postgres -d ticketing -v ON_ERROR_STOP=1 -f sql/optimize.sql    # 3. proven optimisations
psql -U postgres -d ticketing -v ON_ERROR_STOP=1 -f sql/security.sql    # 4. roles, Row-Level Security, guards
psql -U postgres -d ticketing -v ON_ERROR_STOP=1 -f sql/comments.sql    # 5. data dictionary stored in the database

python scripts/generate_data.py --dsn "dbname=ticketing user=postgres password=your_password host=localhost"   # optional demo data
psql -U postgres -d ticketing -f sql/verify_data.sql                     # expect 29 PASS
```

**The order matters** (each file builds on the previous one). All five files can be re-run safely.
Option C, Docker: `docker run -d --name pg -e POSTGRES_PASSWORD=pw -p 5432:5432 postgres:16`, then use Option B with `host=localhost` (not tested here).

### Try it

```bash
psql -d ticketing -f sql/demo_walkthrough.sql      # register, search, book, pay, cancel, and what every role may do
```

Its real output is in [docs/WALKTHROUGH.md](docs/WALKTHROUGH.md). Or explore by hand:

```sql
-- as a superuser, act as the customer-facing service
SET ROLE app_api;
SELECT set_config('app.user_id', '5', false);        -- who is logged in
SELECT count(*) FROM booking;                        -- only user 5's bookings: Row-Level Security
SELECT * FROM api.search_trips((SELECT city_id FROM city WHERE name_en='Tehran'),
                               (SELECT city_id FROM city WHERE name_en='Mashhad'), current_date + 5);
UPDATE wallet SET balance = balance + 1;             -- ERROR: permission denied
RESET ROLE;
```

### Run all tests from a clean server

```bash
bash scripts/rebuild_all.sh        # builds a throw-away database, loads data, runs EVERY test, drops it
```

| Make target | Does |
|---|---|
| `make setup` / `make data` | install without / with demo data |
| `make verify` | the 29 integrity rules |
| `make test` | business-rule, security, concurrency tests and the backup drill |
| `make demo` | the guided walkthrough |
| `make docs` | regenerate ERD images and the data dictionary from the live database |
| `make benchmark` | time the 28 queries and run the index experiments |
| `make rebuild` | everything from zero |

---

## Repository layout

```text
ticketing-db/
├── README.md
├── Makefile
├── sql/
│   ├── schema.sql              1  tables, keys, CHECKs, indexes, partitions, reference data
│   ├── logic.sql               2  triggers, functions, views, materialized view (business rules)
│   ├── optimize.sql            3  BRIN indexes, set-based rewrites, refresh function
│   ├── security.sql            4  roles, Row-Level Security, api schema, guards, password functions
│   ├── comments.sql            5  data dictionary stored as COMMENT ON
│   ├── queries.sql                28 analytical queries
│   ├── verify_data.sql            29 data-integrity rules + statistics
│   ├── test_logic.sql             50 business-rule tests (rolled back)
│   └── demo_walkthrough.sql       guided tour through every role
├── scripts/
│   ├── setup.sh                   one-command installation
│   ├── generate_data.py           hybrid bulk + API demo-data loader
│   ├── test_security.py           86 security tests with real logins
│   ├── concurrency_test.sh        parallel-session tests
│   ├── backup_restore_test.sh     backup and disaster-recovery drill
│   ├── benchmark.py / experiments.py   timing and before/after experiments
│   ├── make_docs.py               generates ERD images + data dictionary from the live database
│   └── rebuild_all.sh             build from zero and run everything
└── docs/
    ├── ERD.md  + erd/*.png|svg    entity-relationship diagrams (overview, complete, one per domain)
    ├── DATA_DICTIONARY.md         every table, column, key, constraint, index, trigger, policy, function
    ├── BUSINESS_RULES.md          rules BR1..BR13 and where each is enforced and tested
    ├── DESIGN.md                  design decisions, normalization, concurrency, limitations, future work
    ├── SECURITY.md                threat model, roles, deployment checklist
    ├── PERFORMANCE.md             benchmark method, results, what was adopted and rejected
    ├── TESTING.md                 test suites and the defects they found
    ├── QUERY_CATALOG.md           the 28 queries with techniques and timings
    ├── ERROR_CODES.md             every error the database raises
    ├── WALKTHROUGH.md             real output of the demo
    └── benchmarks/                raw timings and EXPLAIN plans
```

---

## Architecture

```mermaid
flowchart TB
    client["Web / mobile backend<br/>(role app_api)"] -->|"set_config('app.user_id') then calls"| api
    gw["Bank callback<br/>(role payment_gateway)"] --> core
    job["Cron jobs<br/>(role scheduler)"] --> core
    staff["Support desk / analysts<br/>(roles support_agent, analyst)"] -->|"masked views, column privileges"| tables

    subgraph db["PostgreSQL database"]
        api["schema api<br/>SECURITY DEFINER functions<br/>(the only door for the app)"] --> core["Core logic (public)<br/>create_booking, apply_coupon, pay_booking,<br/>cancel_ticket, expire_pending_bookings ..."]
        core --> tables["30 tables<br/>Row-Level Security, CHECK, FK, partial unique index,<br/>guard triggers, append-only ledger"]
        tables --> audit["audit_log<br/>(monthly partitions)"]
    end
```

**Booking flow:** `create_booking` (seat locked, price by passenger age, 15-minute hold) -> `apply_coupon` (optional) ->
`pay_booking` (wallet part now, remainder to the bank) -> `confirm_gateway_payment` (bank callback) -> tickets **issued**.
If nobody pays, `expire_pending_bookings` releases the seats. `cancel_ticket` applies the penalty by hours left and refunds to the wallet or the bank.

## Domain model

All tables with every column, key and relationship: **[docs/ERD.md](docs/ERD.md)** (zoomable SVG: [docs/erd/erd_full.svg](docs/erd/erd_full.svg)).

[![Complete ERD](docs/erd/erd_full.png)](docs/erd/erd_full.svg)

| Domain | Tables |
|---|---|
| Identity & Access | `app_user`, `role`, `user_role`, `passenger`, `login_attempt` |
| Geography & Providers | `city`, `station`, `provider`, `vehicle`, `route` |
| Trips & Inventory | `trip` (supertype), `flight_trip`, `train_trip`, `bus_trip`, `seat_class`, `trip_seat`, `trip_fare` |
| Booking & Tickets | `booking`, `ticket` |
| Payments, Wallet & Discounts | `payment`, `wallet`, `wallet_transaction`, `coupon`, `coupon_usage`, `cancellation_policy`, `refund` |
| Feedback & Support | `review`, `support_case`, `support_message` |
| Audit | `audit_log` (partitioned by month) |

## Key design ideas

* **Generalization:** `trip` is the supertype of `flight_trip`, `train_trip`, `bus_trip`. A composite foreign key `(trip_id, trip_type)` makes the subtypes disjoint without a trigger.
* **No seat status column:** availability is derived from tickets, and a *partial unique index* makes "one active ticket per seat" unbreakable.
* **Infants have no seat** (`trip_seat_id IS NULL`, enforced by a `CHECK`), and the passenger category comes from the birth date on the travel date.
* **Prices are a grid** `(trip, class, category)`; the price paid is frozen on the ticket (a documented, guarded denormalization).
* **Rules as data:** cancellation penalties live in `cancellation_policy`, protected by an `EXCLUDE` constraint against overlapping ranges.
* **Wallet = balance + append-only ledger**, changeable only through one function; reconciliation is a one-line query.
* **The data dictionary is part of the database** (`COMMENT ON`), and a verification rule fails if anything is left undocumented.

## Business rules

| | Rule | | Rule |
|---|---|---|---|
| BR1 | one active ticket per seat | BR8 | coupon limits and validity |
| BR2 | 15-minute payment hold | BR9 | one use of a coupon per user |
| BR3 | no booking of departed trips | BR10 | wallet never negative |
| BR4 | seats never exceed capacity | BR11 | penalty by hours before departure |
| BR5 | adult / child / infant by age; infants have no seat | BR12 | refund to wallet or bank |
| BR6 | at most 9 passengers per booking | BR13 | one review per booking, after the trip |
| BR7 | price frozen at purchase | | |

Mechanisms and tests for each: [docs/BUSINESS_RULES.md](docs/BUSINESS_RULES.md). Error codes: [docs/ERROR_CODES.md](docs/ERROR_CODES.md).

## Security model

| Role | Purpose | Can | Cannot |
|---|---|---|---|
| `app_api` | the application backend | read **its own rows** (RLS), call `api.*` | write tables, read `password_hash`, call internals |
| `support_agent` | support desk | read operations, masked passengers, work on cases | read raw national ids or password hashes, change bookings |
| `analyst` | reporting | read-only aggregates | any personal data |
| `payment_gateway` | bank callback | confirm payments, credit the wallet | read tables |
| `scheduler` | cron jobs | expire holds, refresh reports, reconcile wallets | read tables |
| `db_admin` | DBA | owner privileges, audit trail | is not a superuser |
| `ticketing_owner` | owns all objects | (no login) | |

Wallet balance, the ledger, the audit log and financial rows are protected by triggers that hold **even against a superuser**.
Details, threat model and the deployment checklist (passwords, TLS, connection pooling): [docs/SECURITY.md](docs/SECURITY.md).

## Verification results

Latest local verification used a freshly created database. The data, business-rule, security and concurrency suites passed; the backup drill has one false-positive password-format check, described in [docs/TESTING.md](docs/TESTING.md).

| Suite | Result |
|---|---|
| `verify_data.sql`: integrity rules over all data | 29 / 29 |
| `test_logic.sql`: business rules and error paths | 50 / 50 |
| `test_security.py`: real logins, RLS, privileges, guards | 86 / 86 |
| `concurrency_test.sh`: 12 sessions on one seat; 25 sessions on 10 seats; 2 payments on one balance | 10 / 10 (exactly 1, exactly 10, exactly 1 winner) |
| `backup_restore_test.sh`: backup, restore to a new database, single-table recovery | 13 / 14 checks passed; the remaining check mistakes a SCRAM hash for plaintext |

Testing also found real defects (an age-boundary bug, an over-strict `CHECK`, a permission bug after hardening); see [docs/TESTING.md](docs/TESTING.md).

## Performance highlights

Measured on about 105,000 tickets (median of 7 runs, identical result sets verified):

| Change | Before | After |
|---|---:|---:|
| Monthly revenue from a materialized view instead of live tables | 382.1 ms | 0.53 ms |
| "My bookings" lookup with `ix_booking_user` | 1.09 ms | 0.04 ms |
| Sold-out trips: deployed trip-filtered function | 392.5 ms | 83.3 ms |
| Tickets from last 7 days: BRIN index, measured with no date index in baseline | 60.2 ms | 7.38 ms |

Full table, method, rejected experiments and caveats: [docs/PERFORMANCE.md](docs/PERFORMANCE.md).

## Demo database

Created by `scripts/generate_data.py` (seeded, about 86 seconds in the verified Windows run); counts and timing vary between runs.

| | | | |
|---|---:|---|---:|
| users | ~20,000 | bookings | ~67,000 |
| saved passengers | ~47,700 | tickets | ~105,000 |
| trips (flight / train / bus) | 3,200 | payments | ~75,000 |
| seats | ~323,000 | refunds | ~7,300 |
| wallet transactions | ~53,000 | reviews / support cases | ~12,000 / ~4,400 |

Size on disk: about 160 MB. Trips run from 120 days in the past to 75 days in the future.

## Operations

| Job | Schedule | How |
|---|---|---|
| Release unpaid holds | every minute | `SELECT expire_pending_bookings();` as `scheduler` |
| Refresh the sales report | every 15 minutes | `SELECT refresh_sales_report();` |
| Wallet reconciliation (must return no rows) | nightly | `SELECT * FROM check_wallet_integrity();` |
| Backup drill | weekly | `bash scripts/backup_restore_test.sh ticketing` |

Examples with `pg_cron` are in the comments of `logic.sql` / `optimize.sql`. Point-in-time recovery is documented in `docs/SECURITY.md` but was **not executed**.

## Known limitations

Hotels and the other Alibaba products are not implemented; round trips are two bookings; the bank gateway is simulated by a function;
the data is synthetic; the database trusts the API to set `app.user_id`; national ids are masked on output but stored in clear text.
The full list with reasoning is in [docs/DESIGN.md](docs/DESIGN.md).

## Troubleshooting

| Symptom | Fix |
|---|---|
| `extension "btree_gist" is not available` | install the PostgreSQL *contrib* package (`postgresql-contrib` on Debian/Ubuntu) |
| `permission denied to create extension` | run as a superuser |
| `FATAL: Peer authentication failed` (Linux) | use `sudo -u postgres ...`, create your own superuser role, or connect with `-h localhost` and a password |
| `database "ticketing" already exists` | `dropdb ticketing` or pass another name to `setup.sh` |
| `test_security.py` cannot log in | it connects to `127.0.0.1` with passwords, so `pg_hba.conf` must allow `scram-sha-256` (or `md5`) for local TCP; set `PGHOST`/`PGPORT` if the server is elsewhere |
| `ModuleNotFoundError: psycopg` / `faker` | `pip install "psycopg[binary]" faker` |
| Scripts ending in `.sh` on Windows | use Option B (plain `psql` commands) or WSL |
| `make docs` fails with `dot not found` | install Graphviz, or skip it: the images are already in `docs/erd/` |

## Documentation index

[ERD](docs/ERD.md) · [Data dictionary](docs/DATA_DICTIONARY.md) · [Business rules](docs/BUSINESS_RULES.md) · [Design](docs/DESIGN.md) ·
[Security](docs/SECURITY.md) · [Performance](docs/PERFORMANCE.md) · [Testing](docs/TESTING.md) · [Query catalog](docs/QUERY_CATALOG.md) ·
[Error codes](docs/ERROR_CODES.md) · [Walkthrough](docs/WALKTHROUGH.md)

*Educational project: not affiliated with any ticketing company. All data is synthetic.*
