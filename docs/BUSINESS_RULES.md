# Business Rules

Every rule has an id (`BR1`..`BR13`), the mechanism that enforces it **inside the database**, and the test that proves it.
The principle: a rule that matters is enforced where the data lives, so no application bug can break it.

| Id | Rule | Enforced by | Proven by |
|---|---|---|---|
| **BR1** | A seat can be sold to only one active booking. | Partial unique index `ux_ticket_active_seat` on `ticket(trip_seat_id) WHERE status IN ('reserved','issued')` (last line of defence) + row lock `SELECT ... FOR UPDATE` / `SKIP LOCKED` in `create_booking`. | `test_logic.sql` ("taken seat cannot be booked again"), verify rule 01, **concurrency tests 1 and 2** (12 and 25 simultaneous sessions) |
| **BR2** | A reservation is held for 15 minutes; if it is not paid, it is released. | `booking.expires_at` set to `now() + 15 min` by `create_booking`; `CHECK` that a pending booking has `expires_at`; `pay_booking` rejects expired holds; job `expire_pending_bookings()`; partial index `ix_booking_pending_exp`. | `test_logic.sql` (expiry, late gateway callback), verify rule 18 and 28 |
| **BR3** | A trip that has departed (or is not `scheduled`) cannot be booked. | Trigger `trg_ticket_rules` (also checked in `create_booking`). | `test_logic.sql` ("booking a departed trip is rejected", direct INSERT rejected) |
| **BR4** | The number of seats of a trip never exceeds the vehicle capacity. | Trigger `trg_trip_seat_capacity` (locks the trip row to serialize inserts). | `test_logic.sql`, verify rule 02 |
| **BR5** | Passengers are adult, child (2 to 11) or infant (under 2); the category is derived from the birth date on the **travel date**; infants have no seat and a separate price. | Function `passenger_category_at`; `CHECK ((passenger_category = 'infant') = (trip_seat_id IS NULL))`; fares per category in `trip_fare`. | `test_logic.sql` (incl. the day-before-2nd-birthday regression), verify rules 20 and 21 |
| **BR6** | A booking has at most 9 passengers. | Trigger `trg_ticket_rules` (locks the booking row) and a check in `create_booking`. | `test_logic.sql` (function path and direct-INSERT path), verify rule 03 |
| **BR7** | The price is fixed at purchase time and does not change if the fare changes later. | `ticket.price_paid` (deliberate denormalization); `booking.subtotal` / `total_amount`. | verify rules 04 and 21 |
| **BR8** | A coupon has an expiry, a discount cap, a minimum purchase and a total usage limit. | Table `coupon` (+ `CHECK`s), function `apply_coupon` (locks the coupon row to serialize counting). | `test_logic.sql`, verify rules 13 and 14 |
| **BR9** | A user can use a coupon only `per_user_limit` times (default once). | `apply_coupon`; `coupon_usage` with composite FK `(booking_id, user_id)`; `UNIQUE(booking_id)` (one coupon per booking). | `test_logic.sql`, verify rule 12 |
| **BR10** | A wallet balance never becomes negative. | `CHECK (balance >= 0)`; the only writer is `wallet_apply()` (row lock); guard trigger `trg_wallet_guard` blocks any other balance change. | `test_logic.sql`, **concurrency test 3** (two payments race for one balance), security tests |
| **BR11** | Cancellation penalty depends on the hours left before departure (default: 72 h or more: 10 %, 24 to 72 h: 30 %, under 24 h: 50 %). | Data table `cancellation_policy` with an `EXCLUDE USING gist` constraint that forbids overlapping ranges; function `get_penalty_percent`; `cancel_ticket`. | `test_logic.sql` (all three tiers + departed), verify rules 09 and 10 |
| **BR12** | A refund goes to the wallet (instant) or to the bank (pending). | `refund.destination` / `status`; `cancel_ticket`. | `test_logic.sql`, verify rule 25 |
| **BR13** | A customer may review only a trip they completed, once per booking. | `UNIQUE(booking_id)` + composite FK `(booking_id, user_id) -> booking` (only the owner) + trigger `trg_review_rules` (booking confirmed and trip arrived). | `test_logic.sql`, verify rule 11 |

## Rules added during implementation

| Id | Rule | Enforced by |
|---|---|---|
| A1 | The refund is the passenger's **share of the amount really paid** (a coupon discount is shared proportionally) times `(100 - penalty)%`, rounded half up on the share, then floored. | `cancel_ticket`; recomputed independently by verify rule 09 |
| A2 | A ticket's seat belongs to the ticket's trip and has the ticket's class. | Composite FK `(trip_seat_id, trip_id)`; trigger `trg_ticket_rules`; verify rule 22 |
| A3 | A trip is exactly one of flight / train / bus (disjoint, total). | Composite FK `(trip_id, trip_type)` from each subtype (disjoint); deferred constraint trigger `ctrg_trip_subtype` (total) |
| A4 | Money history is immutable: the wallet ledger and audit log are append-only; bookings, tickets, payments, refunds and wallets are never deleted. | Triggers `trg_ledger_append_only`, `trg_audit_append_only`, `trg_no_delete`, `trg_wallet_guard` (hold even for a superuser) |
| A5 | A passenger belongs to the user who books them; a user acts only on their own data. | `create_booking` ownership check; Row-Level Security; `api.*` functions read the caller from `app.user_id` |
| A6 | Five failed logins in 15 minutes lock the account. | `api.login`, table `login_attempt` |
| A7 | A payment that arrives after the hold expired is not lost: it is credited to the wallet. | `confirm_gateway_payment` |
| A8 | A booking covers one trip (a round trip is two bookings). | `create_booking` |

The default penalty tiers are data, not code: change them with `UPDATE cancellation_policy`.
