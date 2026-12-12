# Error Codes

Business-rule violations are raised as `RAISE EXCEPTION '<CODE>: <explanation>'` (SQLSTATE `P0001`).
The application matches on the text before the colon, for example `message.split(':')[0]`.
Permission problems are ordinary PostgreSQL errors (`42501`, `permission denied` / `new row violates row-level security policy`).

| Code | Raised by | Meaning |
|---|---|---|
| `NO_ACTOR` | `api.*` | `app.user_id` is not set, or the user is not active. |
| `USER_NOT_ACTIVE` | `create_booking` | The account is suspended or deleted. |
| `TRIP_NOT_FOUND` | `create_booking`, `get_penalty_percent` | Unknown trip. |
| `TRIP_NOT_BOOKABLE` | `create_booking`, `trg_ticket_rules` | Trip is not `scheduled` or has already departed (BR3). |
| `PASSENGER_NOT_OWNED` | `create_booking` | The passenger is not in the caller's saved list. |
| `FARE_NOT_FOUND` | `create_booking` | No price for that class and passenger category. |
| `SEAT_NOT_FOUND` | `create_booking` | The requested seat number does not exist in that class. |
| `SEAT_TAKEN` | `create_booking` | The requested seat already has an active ticket (BR1). |
| `NO_SEAT_AVAILABLE` | `create_booking` | The class is sold out (or every free seat is being booked right now). |
| `BR6_MAX_PASSENGERS` | `create_booking`, `trg_ticket_rules` | A booking needs 1 to 9 passengers. |
| `CLASS_MISMATCH` | `trg_ticket_rules` | Seat class does not match the ticket or the trip type. |
| `CAPACITY_EXCEEDED` | `trg_trip_seat_capacity` | More seats than the vehicle capacity (BR4). |
| `TOTAL_GENERALIZATION` | `ctrg_trip_subtype` | A trip has no matching flight/train/bus row (checked at commit). |
| `BOOKING_NOT_FOUND` | `apply_coupon`, `pay_booking`, `cancel_pending_booking` | Unknown booking, or it belongs to someone else. |
| `BOOKING_NOT_PENDING` | `apply_coupon` | The booking is already paid, expired or cancelled. |
| `BOOKING_EXPIRED` | `pay_booking` | The 15-minute hold is over (BR2). |
| `COUPON_INVALID` | `apply_coupon` | Unknown or inactive code. |
| `COUPON_EXPIRED` | `apply_coupon` | Outside `valid_from` .. `valid_to`. |
| `COUPON_MIN_PURCHASE` | `apply_coupon` | Subtotal is below the coupon minimum. |
| `COUPON_EXHAUSTED` | `apply_coupon` | `max_total_uses` reached. |
| `COUPON_USER_LIMIT` | `apply_coupon` | This user already used it `per_user_limit` times (BR9). |
| `COUPON_ALREADY_APPLIED` | `apply_coupon` | One coupon per booking. |
| `COUPON_AFTER_PAYMENT` | `apply_coupon` | A payment already exists; apply the coupon first. |
| `PAYMENT_IN_PROGRESS` | `pay_booking` | A gateway payment is already waiting for the bank. |
| `BAD_AMOUNT` | `pay_booking`, `wallet_apply` | Amount out of range or not positive. |
| `INSUFFICIENT_WALLET_BALANCE` | `wallet_apply` | The wallet does not hold enough (BR10). |
| `WALLET_NOT_FOUND` | `wallet_apply` | The user has no wallet. |
| `PAYMENT_NOT_FOUND` / `PAYMENT_NOT_PENDING` | `confirm_gateway_payment` | Unknown payment, or it is not an initiated gateway payment. |
| `TICKET_NOT_FOUND` | `cancel_ticket` | Unknown ticket. |
| `TICKET_NOT_CANCELLABLE` | `cancel_ticket` | Only `issued` tickets can be cancelled. |
| `TRIP_DEPARTED` | `get_penalty_percent`, `cancel_ticket` | Cancelling after departure is impossible. |
| `NO_POLICY` | `get_penalty_percent` | No cancellation policy row covers the remaining hours. |
| `BAD_DESTINATION` | `cancel_ticket` | Destination must be `wallet` or `bank`. |
| `FORBIDDEN` | `cancel_ticket` | Not the owner and not support/admin. |
| `BR13_NOT_COMPLETED` | `trg_review_rules` | A review needs a confirmed booking whose trip has arrived. |
| `WEAK_PASSWORD` | `api.register_user` | Fewer than 8 characters. |
| `EMAIL_OR_PHONE_TAKEN` | `api.register_user` | Already registered. |
| `BAD_INPUT` | `api.register_user` | E-mail format is invalid. |
| `ACCOUNT_LOCKED` | `api.login` | 5 failed attempts in 15 minutes. |
| `WALLET_DIRECT_UPDATE` | `trg_wallet_guard` | Balance changed outside `wallet_apply()`. |
| `WALLET_IMMUTABLE` | `trg_wallet_guard` | Wallets are never deleted and never change owner. |
| `APPEND_ONLY` | `trg_append_only` | UPDATE/DELETE on the ledger or the audit log. |
| `NO_HARD_DELETE` | `trg_no_hard_delete` | DELETE on booking, ticket, payment or refund. |

Declarative constraints (`CHECK`, `UNIQUE`, `FOREIGN KEY`, `EXCLUDE`) raise the standard PostgreSQL errors
`23514`, `23505`, `23503`, `23P01`; the constraint name in the message tells which rule fired.
