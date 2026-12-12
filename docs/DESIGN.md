# Design Document

How the database was designed, why each decision was made, and what was deliberately left out.
The order follows the classical stages: requirements, conceptual (ER), logical (relational, normalization), physical (PostgreSQL), then the logic and security layers.

## 1. Scope

The assignment: build a database comparable to an online travel-ticket site (alibaba.ir): every kind of table and feature the site exposes, not a copy of its private schema.

| Area | Status |
|---|---|
| Flights, trains, buses: search, seat selection, booking, payment, tickets, cancellation and refund | **Implemented** |
| Accounts, saved passengers, wallet, coupons, reviews, support desk, reports, audit | **Implemented** |
| Security (roles, row-level security, masking), backup and recovery drill | **Implemented** |
| Hotels, villas, tours, travel insurance, visas | **Not implemented** (scoped out; a design sketch is in section 10) |
| Real bank gateway, e-mail/SMS, web UI | Out of scope; the gateway callback is a function (`confirm_gateway_payment`) |
| Round trips and multi-leg itineraries | Not implemented (a round trip is two bookings) |

Depth over breadth: the transport core was built to production-style quality (concurrency, security, tests) instead of covering every product shallowly.

## 2. Conceptual design: main decisions

1. **Generalization for trips.** Flights, trains and buses share most attributes (route, times, vehicle, seats, fares). `trip` holds the common part; `flight_trip`, `train_trip`, `bus_trip` hold the specific part. A new kind of trip means one new table, no change to booking, payment or refund. The subtypes are made *disjoint* by a composite foreign key `(trip_id, trip_type)`, and *total* by a deferred constraint trigger.
2. **Passenger is separate from user.** A customer buys tickets for family. `passenger` is the saved-passenger list; `ticket` points to a passenger, `booking` to the buyer.
3. **No `status` on `trip_seat`.** Availability is derived from `ticket`. A stored seat status would be a second source of truth that can disagree with the tickets. A partial unique index makes the derived rule unbreakable.
4. **Prices are a grid** `(trip, seat class, passenger category) -> price` in `trip_fare`, not columns such as `adult_price`, `child_price`. New categories need no schema change.
5. **Business parameters are data.** Cancellation penalties live in `cancellation_policy` (with an `EXCLUDE` constraint against overlapping ranges). Coupons carry their own limits.
6. **Wallet = balance + ledger.** `wallet.balance` is fast to read; `wallet_transaction` is the audit trail, each row storing `balance_after` so the chain can be verified.
7. **A booking is a short-lived hold.** `booking.expires_at` implements the 15-minute reservation.

## 3. Logical design and normalization

The ER diagram was converted by the usual rules: strong entity to table; 1:N to a foreign key on the N side; M:N to a junction table (`user_role`); 1:1 to a unique foreign key (`wallet.user_id`); generalization to a supertype table plus subtype tables whose primary key is also a foreign key; two relationships to the same table (`route` origin and destination) to two columns.

**Normal forms.** All tables are in **BCNF** except for the deliberate denormalizations listed below. One violation was removed during design:

* `trip.provider_id` made a transitive dependency (`trip -> vehicle -> provider`), violating 3NF. The column was dropped; the provider is reached through `vehicle`.
* Two other columns of the first ER draft were dropped as redundant: `trip_seat.status` (derivable from tickets) and `trip.total_capacity` (equals `vehicle.capacity`).

**Deliberate denormalizations** (each protected by a constraint or a single writer):

| Column | Why it is stored | How consistency is kept |
|---|---|---|
| `ticket.price_paid` | A later fare change must not rewrite history (BR7). | Written once, when the ticket is created; verify rule 21 compares it with the fare grid. |
| `booking.subtotal`, `total_amount` | Final amounts at purchase time. | `CHECK (total_amount = subtotal - discount_amount)`; verify rule 04. |
| `ticket.trip_id` | Infants have no seat, but their ticket still needs a trip; also fast lookups. | Composite FK `(trip_seat_id, trip_id)` proves the seat belongs to that trip. |
| `ticket.seat_class_id` | Infants have no seat but do have a fare class. | Trigger `trg_ticket_rules`; verify rule 22. |
| `wallet_transaction.balance_after` | Auditable ledger without recomputation. | Only `wallet_apply()` inserts; verify rules 06 and 07. |
| `audit_log.old_data`, `new_data` (JSONB) | One generic audit table for every table. | Generic trigger; deliberately outside 1NF, never joined. |

## 4. Physical design (PostgreSQL)

| Decision | Reason |
|---|---|
| `BIGINT GENERATED ALWAYS AS IDENTITY` keys | Standard SQL, cannot be overridden by accident. |
| Money as `NUMERIC(14,0)` Rial | Exact arithmetic; floating point is never used for money. |
| `TIMESTAMPTZ` everywhere | Unambiguous instants; reports convert to `Asia/Tehran`. |
| Status columns as `TEXT` + `CHECK ... IN (...)` | Adding a value is a cheap constraint change, unlike `ALTER TYPE` on an `ENUM`. |
| Partial unique index `ux_ticket_active_seat` | Expresses "one active ticket per seat" (BR1) exactly. |
| Composite foreign keys | Carry business rules (`ticket` seat/trip, subtypes, review owner, coupon owner) with no trigger. |
| `EXCLUDE USING gist` on `cancellation_policy` | A database-level proof that penalty ranges never overlap. |
| Partial index `ix_booking_pending_exp` (16 kB) | The expiry job scans only pending bookings. |
| BRIN indexes on `created_at` | 24 kB each instead of about 2 MB, for append-only tables (benchmark E11). |
| `audit_log` partitioned by month | Old months can be detached or archived cheaply. |
| Soft delete on users | Financial history must keep referring to the user. |

**Why only `audit_log` is partitioned.** In PostgreSQL the primary key of a partitioned table must include the partition key, and every foreign key that points to it must then carry that key too. Partitioning `booking` or `ticket` by date would force a composite key through `payment`, `refund`, `review`, `coupon_usage`, `support_case` and more. Nothing references `audit_log`, so partitioning it is free. (The first plan also named bookings; this is the corrected decision.)

## 5. Concurrency design

The classic problem: many customers want the same seat at the same moment.

* Isolation level: `READ COMMITTED` (the default).
* **A specific seat** is locked with `SELECT ... FOR UPDATE`, then re-checked in a new statement (fresh snapshot). A competitor waits for the lock, then sees the committed ticket and gets `SEAT_TAKEN`.
* **Automatic seat choice** uses `FOR UPDATE SKIP LOCKED`: sessions never wait for each other; each takes a different free seat. Trade-off: if every free seat is locked by sessions that have not committed, a caller may get `NO_SEAT_AVAILABLE` although one of them may still roll back.
* **Last line of defence:** the partial unique index. Even a buggy function cannot sell a seat twice.
* **Lock order is always** `booking -> coupon / wallet / payment`, which rules out deadlocks. `confirm_gateway_payment` reads the booking id first so it can lock the booking before the payment.
* The wallet row is locked in `wallet_apply`, so two simultaneous payments cannot both spend the same balance.

Proof: `scripts/concurrency_test.sh` (see `TESTING.md`).

## 6. Logic layer

Rules live in PL/pgSQL functions and triggers (see `DATA_DICTIONARY.md`, "Function reference", and `ERROR_CODES.md`).

`create_booking` -> `apply_coupon` -> `pay_booking` (wallet part now, rest as an initiated gateway payment) -> `confirm_gateway_payment` (bank callback) -> tickets issued by `finalize_booking`. Failure paths: `cancel_pending_booking`, `expire_pending_bookings` (job), `cancel_ticket` (penalty + refund).

Two pieces of arithmetic are worth knowing:

* **Passenger category** = completed years on the travel date (`date_part('year', age(...))`): under 2 infant, under 12 child, else adult.
* **Refund** = `floor( round(price_paid * total_amount / subtotal) * (100 - penalty) / 100 )`. The coupon discount is shared between tickets in proportion to price. `verify_data.sql` recomputes this independently for every refund.

## 7. Security design

Summary (full detail in `SECURITY.md`): the application role cannot write to tables and calls only `api.*` functions; Row-Level Security cuts reads to the logged-in user and fails closed; staff roles see masked or anonymised data; money tables are protected by guard triggers that hold even for a superuser; passwords are bcrypt-hashed inside the database; backups are restore-tested.

## 8. Demo data

`scripts/generate_data.py` builds about 20,000 users, 3,200 trips, 323,000 seats, 67,000 bookings and 105,000 tickets. It took about 86 seconds in the verified Windows 11 Pro, PostgreSQL 18.6 and Python 3.11.0 run; timing varies by machine. It is **hybrid**: a bulk `COPY` load (user triggers off, foreign keys and checks on) for volume, then 400 booking flows through the real functions with all triggers on, including requests that must be rejected. The data is synthetic (Persian names from Faker, valid-checksum national ids, prices from a distance formula, a seeded random generator). The 29 rules of `verify_data.sql` then check the result.

## 9. Known limitations

* **Hotels and the other products are not implemented** (section 10).
* The database trusts the API to set `app.user_id` honestly; RLS protects against bugs and injection, not against a fully compromised API server.
* Without a user filter the customer policy on `ticket` costs a table scan (about 140 ms for 105,000 rows). Real API queries filter by `booking_id` and stay fast. Copying `user_id` into `ticket` would make it index-only, at the price of denormalization.
* National ids and passport numbers are stored in clear text and masked on output only; column encryption needs key management outside this project.
* Point-in-time recovery was **documented but not executed**; the tested recovery is the logical backup drill.
* Vehicles have no positional continuity in the demo data (a plane may "teleport" between consecutive trips) and the demo load factors are uneven (bus 74 %, flight 32 %, train 28 %).
* Single node; no replication, no connection pooler configuration.
* Gateway, SMS and e-mail are simulated by function calls. Jalali (Persian) calendar conversion is left to the application.

## 10. Future work: how hotels would fit

Hotels need inventory per **night**, not per seat. A sketch that reuses most of the system:

* `hotel(city_id, name, stars, provider_id, ...)`, `room_type(hotel_id, name, max_guests, ...)`.
* `room_inventory(room_type_id, stay_date, rooms_total, rooms_sold, price)` with primary key `(room_type_id, stay_date)`; a check `rooms_sold <= rooms_total`; booking locks the dates it needs `FOR UPDATE` in date order.
* Generalize `ticket` into a `booking_item` supertype with subtypes `ticket` and `stay`, so `booking`, `payment`, `wallet`, `coupon`, `refund` (with a hotel cancellation policy per `provider_type`), `review` and `support_case` are reused unchanged.
* Other additions: itineraries for round trips and multi-leg journeys (`itinerary`, `itinerary_leg`), a seat map, baggage as a separate product, dynamic pricing rules.
