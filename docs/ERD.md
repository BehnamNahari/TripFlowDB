# Entity-Relationship Diagrams

> **Generated** from the live database by `scripts/make_docs.py`, so the diagrams always match the real schema. Images are in `docs/erd/` (SVG scales without loss; open it in a browser to zoom).

## How to read the diagrams

* **Bold** column = primary key; *italic* = nullable; `FK` foreign key; `UQ` unique.
* Crow's-foot notation. At the parent end: a double bar = exactly one, bar + circle = zero or one. At the child end: crow's foot + circle = zero or many, bar + circle = zero or one (1:1 / subtype).
* Mermaid blocks below render directly on GitHub; the PNG/SVG images are the polished versions.

## 1. Overview of the domains

![Domain overview](erd/erd_overview.png)

```mermaid
flowchart LR
    identity["<b>Identity & Access</b><br/>app_user<br/>role<br/>user_role<br/>passenger<br/>login_attempt"]
    geo["<b>Geography & Providers</b><br/>city<br/>station<br/>provider<br/>vehicle<br/>route"]
    trips["<b>Trips & Inventory</b><br/>trip<br/>flight_trip<br/>train_trip<br/>bus_trip<br/>seat_class<br/>trip_seat<br/>trip_fare"]
    booking["<b>Booking & Tickets</b><br/>booking<br/>ticket"]
    money["<b>Payments, Wallet & Discounts</b><br/>payment<br/>wallet<br/>wallet_transaction<br/>coupon<br/>coupon_usage<br/>cancellation_policy<br/>refund"]
    service["<b>Feedback & Support</b><br/>review<br/>support_case<br/>support_message"]
    audit["<b>Audit</b><br/>audit_log"]
    geo -->|"2 FK"| trips
    identity -->|"2 FK"| booking
    trips -->|"3 FK"| booking
    booking -->|"3 FK"| money
    identity -->|"2 FK"| money
    booking -->|"2 FK"| service
    identity -->|"3 FK"| service
```

## 2. Complete ERD

All 30 tables. SVG (zoomable): [erd/erd_full.svg](erd/erd_full.svg)

[![Complete ERD](erd/erd_full.png)](erd/erd_full.svg)

## 3. Identity & Access

Accounts, application roles, the saved-passenger list and the login lock-out log. Customers and staff share `app_user`; passengers are separate because a customer buys tickets for family and friends.

![Identity & Access](erd/erd_identity.png)

<details><summary>Mermaid version (renders on GitHub)</summary>

```mermaid
erDiagram
    app_user ||--o{ user_role : "user_id"
    role ||--o{ user_role : "role_id"
    app_user ||--o{ passenger : "owner_user_id"
    app_user ||--o{ booking : "user_id"
    passenger ||--o{ ticket : "passenger_id"
    app_user ||--o| wallet : "user_id"
    app_user ||--o{ coupon_usage : "user_id"
    app_user ||--o{ support_case : "user_id"
    app_user |o--o{ support_case : "assigned_to"
    app_user ||--o{ support_message : "sender_id"
    app_user {
        bigint user_id PK
        text email
        text phone UK
        text password_hash
        text first_name
        text last_name
        text status "active / suspended / deleted"
        timestamptz created_at
        timestamptz updated_at
        timestamptz deleted_at
    }
    role {
        bigint role_id PK
        text name UK
    }
    user_role {
        bigint user_id PK, FK
        bigint role_id PK, FK
    }
    passenger {
        bigint passenger_id PK
        bigint owner_user_id FK
        text first_name
        text last_name
        text national_id
        text passport_no
        date birth_date
        text gender "male / female"
        text nationality
        timestamptz created_at
        timestamptz updated_at
    }
    login_attempt {
        bigint attempt_id PK
        text email
        bigint user_id
        boolean success
        timestamptz attempted_at
    }
```

</details>

## 4. Geography & Providers

Where journeys start and end and who operates them. Routes are directed (A to B and B to A are two rows). A trip's operator is reached through its vehicle, never stored twice (3NF).

![Geography & Providers](erd/erd_geo.png)

<details><summary>Mermaid version (renders on GitHub)</summary>

```mermaid
erDiagram
    city ||--o{ station : "city_id"
    provider ||--o{ vehicle : "provider_id"
    station ||--o{ route : "origin_station_id"
    station ||--o{ route : "destination_station_id"
    vehicle ||--o{ trip : "vehicle_id"
    route ||--o{ trip : "route_id"
    city {
        bigint city_id PK
        text name_fa
        text name_en
        text province
    }
    station {
        bigint station_id PK
        bigint city_id FK
        text station_type "airport / train_station / bus_terminal"
        text name
        text code UK
    }
    provider {
        bigint provider_id PK
        text name UK
        text provider_type "airline / rail / bus_company"
        text phone
        text email
        boolean is_active
    }
    vehicle {
        bigint vehicle_id PK
        bigint provider_id FK
        text vehicle_type "airplane / train / bus"
        text model
        text registration_code UK
        integer capacity
    }
    route {
        bigint route_id PK
        bigint origin_station_id FK
        bigint destination_station_id FK
        integer distance_km
    }
```

</details>

## 5. Trips & Inventory

A generalization: `trip` is the supertype, `flight_trip`, `train_trip` and `bus_trip` the subtypes. The composite foreign key (trip_id, trip_type) makes the subtypes disjoint without a trigger. `trip_seat` holds every physical seat and deliberately has no status column: availability is derived from `ticket`. `trip_fare` is the price grid.

![Trips & Inventory](erd/erd_trips.png)

<details><summary>Mermaid version (renders on GitHub)</summary>

```mermaid
erDiagram
    vehicle ||--o{ trip : "vehicle_id"
    route ||--o{ trip : "route_id"
    trip ||--o{ flight_trip : "trip_id,trip_type"
    trip ||--o{ train_trip : "trip_id,trip_type"
    trip ||--o{ bus_trip : "trip_id,trip_type"
    trip ||--o{ trip_seat : "trip_id"
    seat_class ||--o{ trip_seat : "seat_class_id"
    trip ||--o{ trip_fare : "trip_id"
    seat_class ||--o{ trip_fare : "seat_class_id"
    trip ||--o{ ticket : "trip_id"
    seat_class ||--o{ ticket : "seat_class_id"
    trip_seat |o--o{ ticket : "trip_seat_id,trip_id"
    trip {
        bigint trip_id PK
        text trip_type "flight / train / bus"
        bigint vehicle_id FK
        bigint route_id FK
        timestamptz departure_time
        timestamptz arrival_time
        text status "scheduled / cancelled / departed / completed"
        timestamptz created_at
        timestamptz updated_at
    }
    flight_trip {
        bigint trip_id PK, FK
        text trip_type FK
        text flight_number
        text terminal
        integer baggage_allowance_kg
    }
    train_trip {
        bigint trip_id PK, FK
        text trip_type FK
        text train_number
        boolean has_meal
        text compartment_type
    }
    bus_trip {
        bigint trip_id PK, FK
        text trip_type FK
        text bus_class "standard / vip / sleeper"
        boolean has_wc
        boolean has_wifi
    }
    seat_class {
        bigint seat_class_id PK
        text trip_type "flight / train / bus"
        text name
    }
    trip_seat {
        bigint trip_seat_id PK
        bigint trip_id FK
        bigint seat_class_id FK
        text seat_number
    }
    trip_fare {
        bigint trip_id PK, FK
        bigint seat_class_id PK, FK
        text passenger_category PK "adult / child / infant"
        numeric price
    }
```

</details>

## 6. Booking & Tickets

The heart of the system. A booking carries the 15-minute payment hold; a ticket is one passenger on one trip. A partial unique index guarantees a seat has at most one active ticket, and a composite foreign key guarantees the seat belongs to the ticket's trip. Infants have no seat (`trip_seat_id` is NULL).

![Booking & Tickets](erd/erd_booking.png)

<details><summary>Mermaid version (renders on GitHub)</summary>

```mermaid
erDiagram
    app_user ||--o{ booking : "user_id"
    booking ||--o{ ticket : "booking_id"
    passenger ||--o{ ticket : "passenger_id"
    trip ||--o{ ticket : "trip_id"
    seat_class ||--o{ ticket : "seat_class_id"
    trip_seat |o--o{ ticket : "trip_seat_id,trip_id"
    booking ||--o{ payment : "booking_id"
    booking ||--o{ coupon_usage : "booking_id,user_id"
    ticket ||--o{ refund : "ticket_id"
    booking ||--o{ review : "booking_id,user_id"
    booking |o--o{ support_case : "booking_id"
    booking {
        bigint booking_id PK
        bigint user_id FK
        text status "pending / confirmed / expired / cancelled"
        timestamptz expires_at
        numeric subtotal
        numeric discount_amount
        numeric total_amount
        timestamptz created_at
        timestamptz updated_at
    }
    ticket {
        bigint ticket_id PK
        bigint booking_id FK
        bigint passenger_id FK
        bigint trip_id FK
        bigint trip_seat_id FK
        bigint seat_class_id FK
        text passenger_category "adult / child / infant"
        numeric price_paid
        text ticket_number UK
        text status "reserved / issued / cancelled / refunded"
        timestamptz created_at
        timestamptz updated_at
    }
```

</details>

## 7. Payments, Wallet & Discounts

Money. A booking can have several payment attempts (wallet part + bank part). The wallet balance is backed by an append-only ledger. Cancellation penalties live in a data table, not in code.

![Payments, Wallet & Discounts](erd/erd_money.png)

<details><summary>Mermaid version (renders on GitHub)</summary>

```mermaid
erDiagram
    booking ||--o{ payment : "booking_id"
    app_user ||--o| wallet : "user_id"
    wallet ||--o{ wallet_transaction : "wallet_id"
    payment |o--o{ wallet_transaction : "related_payment_id"
    refund |o--o{ wallet_transaction : "related_refund_id"
    coupon ||--o{ coupon_usage : "coupon_id"
    app_user ||--o{ coupon_usage : "user_id"
    booking ||--o{ coupon_usage : "booking_id,user_id"
    ticket ||--o{ refund : "ticket_id"
    payment {
        bigint payment_id PK
        bigint booking_id FK
        text method "gateway / wallet"
        numeric amount
        text status "initiated / success / failed"
        text gateway_ref
        timestamptz paid_at
        timestamptz created_at
    }
    wallet {
        bigint wallet_id PK
        bigint user_id FK, UK
        numeric balance
        timestamptz updated_at
    }
    wallet_transaction {
        bigint tx_id PK
        bigint wallet_id FK
        text tx_type "deposit / payment / refund"
        numeric amount
        numeric balance_after
        bigint related_payment_id FK
        bigint related_refund_id FK
        timestamptz created_at
    }
    coupon {
        bigint coupon_id PK
        text code UK
        text discount_type "percent / fixed"
        numeric discount_value
        numeric max_discount
        numeric min_purchase
        timestamptz valid_from
        timestamptz valid_to
        integer max_total_uses
        integer per_user_limit
        boolean is_active
    }
    coupon_usage {
        bigint usage_id PK
        bigint coupon_id FK
        bigint user_id FK
        bigint booking_id FK, UK
        timestamptz used_at
    }
    cancellation_policy {
        bigint policy_id PK
        text trip_type "flight / train / bus"
        integer min_hours_before
        integer max_hours_before
        integer penalty_percent
    }
    refund {
        bigint refund_id PK
        bigint ticket_id FK
        integer penalty_percent
        numeric refund_amount
        text destination "wallet / bank"
        text status "pending / completed / failed"
        timestamptz created_at
    }
```

</details>

## 8. Feedback & Support

One review per booking (only by its owner, only after the trip). Support cases are named `support_case` to avoid confusion with travel tickets.

![Feedback & Support](erd/erd_service.png)

<details><summary>Mermaid version (renders on GitHub)</summary>

```mermaid
erDiagram
    booking ||--o{ review : "booking_id,user_id"
    app_user ||--o{ support_case : "user_id"
    booking |o--o{ support_case : "booking_id"
    app_user |o--o{ support_case : "assigned_to"
    support_case ||--o{ support_message : "case_id"
    app_user ||--o{ support_message : "sender_id"
    review {
        bigint review_id PK
        bigint booking_id FK, UK
        bigint user_id FK
        integer rating
        text comment
        timestamptz created_at
    }
    support_case {
        bigint case_id PK
        bigint user_id FK
        bigint booking_id FK
        bigint assigned_to FK
        text subject
        text status "open / in_progress / resolved / closed"
        text priority "low / normal / high / urgent"
        timestamptz created_at
        timestamptz updated_at
    }
    support_message {
        bigint message_id PK
        bigint case_id FK
        bigint sender_id FK
        text body
        timestamptz sent_at
    }
```

</details>

## 9. Audit

Append-only change history, range-partitioned by month. Filled by one generic trigger; passwords are never logged.

![Audit](erd/erd_audit.png)

<details><summary>Mermaid version (renders on GitHub)</summary>

```mermaid
erDiagram
    audit_log {
        bigint log_id PK
        text table_name
        bigint record_id
        text action "INSERT / UPDATE / DELETE"
        jsonb old_data
        jsonb new_data
        bigint actor_id
        timestamptz created_at PK
    }
```

</details>

## 10. Relationship table

Every foreign key of the schema. Cardinality is read parent : child.

| Parent | Child | Foreign key | Cardinality | On parent delete |
|---|---|---|---|---|
| `app_user` | `booking` | `user_id` | 1 : 0..N | NO ACTION |
| `booking` | `ticket` | `booking_id` | 1 : 0..N | NO ACTION |
| `passenger` | `ticket` | `passenger_id` | 1 : 0..N | NO ACTION |
| `seat_class` | `ticket` | `seat_class_id` | 1 : 0..N | NO ACTION |
| `trip` | `ticket` | `trip_id` | 1 : 0..N | NO ACTION |
| `trip_seat` | `ticket` | `trip_seat_id, trip_id` | 0..1 : 0..N | NO ACTION |
| `station` | `route` | `origin_station_id` | 1 : 0..N | NO ACTION |
| `station` | `route` | `destination_station_id` | 1 : 0..N | NO ACTION |
| `city` | `station` | `city_id` | 1 : 0..N | NO ACTION |
| `provider` | `vehicle` | `provider_id` | 1 : 0..N | NO ACTION |
| `app_user` | `passenger` | `owner_user_id` | 1 : 0..N | NO ACTION |
| `app_user` | `user_role` | `user_id` | 1 : 0..N | CASCADE |
| `role` | `user_role` | `role_id` | 1 : 0..N | RESTRICT |
| `app_user` | `coupon_usage` | `user_id` | 1 : 0..N | NO ACTION |
| `booking` | `coupon_usage` | `booking_id, user_id` | 1 : 0..N | NO ACTION |
| `coupon` | `coupon_usage` | `coupon_id` | 1 : 0..N | NO ACTION |
| `booking` | `payment` | `booking_id` | 1 : 0..N | NO ACTION |
| `ticket` | `refund` | `ticket_id` | 1 : 0..N | NO ACTION |
| `app_user` | `wallet` | `user_id` | 1 : 0..1 | NO ACTION |
| `payment` | `wallet_transaction` | `related_payment_id` | 0..1 : 0..N | NO ACTION |
| `refund` | `wallet_transaction` | `related_refund_id` | 0..1 : 0..N | NO ACTION |
| `wallet` | `wallet_transaction` | `wallet_id` | 1 : 0..N | NO ACTION |
| `booking` | `review` | `booking_id, user_id` | 1 : 0..N | NO ACTION |
| `app_user` | `support_case` | `user_id` | 1 : 0..N | NO ACTION |
| `app_user` | `support_case` | `assigned_to` | 0..1 : 0..N | NO ACTION |
| `booking` | `support_case` | `booking_id` | 0..1 : 0..N | NO ACTION |
| `app_user` | `support_message` | `sender_id` | 1 : 0..N | NO ACTION |
| `support_case` | `support_message` | `case_id` | 1 : 0..N | CASCADE |
| `trip` | `bus_trip` | `trip_id, trip_type` | 1 : 0..N | CASCADE |
| `trip` | `flight_trip` | `trip_id, trip_type` | 1 : 0..N | CASCADE |
| `trip` | `train_trip` | `trip_id, trip_type` | 1 : 0..N | CASCADE |
| `route` | `trip` | `route_id` | 1 : 0..N | NO ACTION |
| `vehicle` | `trip` | `vehicle_id` | 1 : 0..N | NO ACTION |
| `seat_class` | `trip_fare` | `seat_class_id` | 1 : 0..N | NO ACTION |
| `trip` | `trip_fare` | `trip_id` | 1 : 0..N | CASCADE |
| `seat_class` | `trip_seat` | `seat_class_id` | 1 : 0..N | NO ACTION |
| `trip` | `trip_seat` | `trip_id` | 1 : 0..N | CASCADE |

### Design notes that the diagram cannot show

* **Composite foreign keys** carry business rules: `ticket (trip_seat_id, trip_id) -> trip_seat` (the seat belongs to the ticket's trip), `flight_trip / train_trip / bus_trip (trip_id, trip_type) -> trip` (disjoint subtypes), `review` and `coupon_usage (booking_id, user_id) -> booking` (only the owner).
* **Not drawn as relationships**: `audit_log.record_id` (generic, points at any table), `wallet_transaction.related_*` are real FKs and are drawn.
* `audit_log` is range-partitioned by month; its partitions are omitted.
