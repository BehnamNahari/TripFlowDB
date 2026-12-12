# End-to-end walkthrough

> The output below is the **real output** of `sql/demo_walkthrough.sql` on the demo database (about 105,000 tickets). Ids, dates and random values differ on every run. The `ERROR` lines in steps 7, 8 and 9 are intentional: they prove what each role cannot do.

Run it yourself:

```bash
psql -d ticketing -f sql/demo_walkthrough.sql
```

The script plays six roles with `SET ROLE`: `app_api` (the customer-facing service), `payment_gateway`, `support_agent`, `analyst`, `scheduler` and `db_admin`.

## Step 0. Setup (superuser): a demo coupon and some handles

A superuser creates a demo coupon and prepares a few handles. Nothing here is visible to customers.

```text

```

## Step 1. Customer registers and logs in (role app_api)

`api.register_user` hashes the password with bcrypt **inside the database**. `api.login` returns the user id for the right password and `NULL` for a wrong one (it never says which part was wrong). The API then declares who is calling with `set_config('app.user_id', ...)`; from now on Row-Level Security filters every read.

```text
 login_ok | wrong_password_rejected 
----------+-------------------------
 t        | t
(1 row)

 acting_as 
-----------
 20018
(1 row)
```

## Step 2. Customer saves three passengers: adult, child, infant

Three passengers are saved: an adult, a child and an infant. The policy `p_passenger_api` only lets the customer insert passengers owned by themselves.

```text

```

## Step 3. Search Tehran -> Mashhad (any trip type)

The first query browses the trips the customer could take (readable reference tables). `api.search_trips` is the public search: provider, times, lowest adult price and free seats.

```text
 trip_type |    provider    | departs_tehran_time |     from_station     |     to_station      | min_adult_price | available_seats 
-----------+----------------+---------------------+----------------------+---------------------+-----------------+-----------------
 train     | فدک            | 2026-12-17 09:00    | ایستگاه راه‌آهن تهران | ایستگاه راه‌آهن مشهد |        11400000 |             126
 train     | سیر و سفر ریلی | 2026-12-17 12:00    | ایستگاه راه‌آهن تهران | ایستگاه راه‌آهن مشهد |        10590000 |             170
(2 rows)
```

## Step 4. Book the trip for all three: seats are chosen and locked, fares depend on age

`api.create_booking` locks the seats (`FOR UPDATE`), derives each passenger category **from the birth date on the travel date**, prices each ticket by category and starts the **15-minute payment hold**. The infant gets no seat (`(no seat)`) and a reduced fare.

```text
 booking_id | status  |  hold_left  | subtotal | total_amount 
------------+---------+-------------+----------+--------------
      67778 | pending | 14 min 59 s | 17100000 |     17100000
(1 row)

 ticket_id | first_name | passenger_category |   seat    | price_paid |  status  
-----------+------------+--------------------+-----------+------------+----------
    105531 | Demo       | adult              | 1-4       |   11400000 | reserved
    105532 | Sara       | child              | 1-6       |    5700000 | reserved
    105533 | Baby       | infant             | (no seat) |          0 | reserved
(3 rows)
```

## Step 5. Apply coupon, then pay from the wallet (after the bank confirmed a top-up)

The coupon gives 10 percent, capped at 5,000,000 Rial. The `payment_gateway` role then credits the wallet (as if the bank confirmed a top-up). `api.pay_booking` pays the full total from the wallet, so `NULL` means no gateway payment is needed: the booking is `confirmed`, tickets get numbers, and the ledger shows `deposit` and `payment` with the running `balance_after`.

```text
 discount 
----------
  1710000
(1 row)

 wallet_balance_after_topup 
----------------------------
                   16390000
(1 row)

 gateway_payment_needed 
------------------------
                 (null)
(1 row)

 booking_id |  status   | total_amount 
------------+-----------+--------------
      67778 | confirmed |     15390000
(1 row)

 ticket_number | first_name | status 
---------------+------------+--------
 TK0000105531  | Demo       | issued
 TK0000105532  | Sara       | issued
 TK0000105533  | Baby       | issued
(3 rows)

 tx_type |  amount  | balance_after 
---------+----------+---------------
 deposit | 16390000 |      16390000
 payment | 15390000 |       1000000
(2 rows)
```

## Step 6. Customer cancels the adult ticket: penalty by hours left, refund to wallet

Cancelling the adult ticket more than 72 hours before departure costs a 10 percent penalty (`cancellation_policy`). The refund is the adult's **share of what was really paid after the coupon** times 90 percent, credited to the wallet at once.

```text
 penalty_percent | refund_amount | destination |  status   
-----------------+---------------+-------------+-----------
              10 |       9234000 | wallet      | completed
(1 row)

 wallet_balance 
----------------
       10234000
(1 row)
```

## Step 7. What the customer role can NOT do (the ERRORs below are the expected result)

The expected refusals: with no `WHERE` clause only the customer's own booking is visible (RLS); a direct `UPDATE` of the wallet, reading `password_hash`, calling the internal `wallet_deposit` and deleting tickets are all rejected with `permission denied`.

```text
 bookings_i_can_see 
--------------------
                  1
(1 row)

psql:sql/demo_walkthrough.sql:92: ERROR:  permission denied for table wallet
psql:sql/demo_walkthrough.sql:93: ERROR:  permission denied for table app_user
psql:sql/demo_walkthrough.sql:94: ERROR:  permission denied for function wallet_deposit
psql:sql/demo_walkthrough.sql:95: ERROR:  permission denied for table ticket
```

## Step 8. Support agent: sees all bookings but only MASKED passenger data

Support sees every booking, but passengers only through the masked view (first 3 and last 2 digits of the national id). The raw table is closed to them.

```text
 acting_as_support 
-------------------
 20001
(1 row)

 sees_all_bookings 
-------------------
 t
(1 row)

 first_name | national_id_masked | birth_date 
------------+--------------------+------------
 Demo       | 001*****78         | 1990-05-20
 Sara       | 008*****21         | 2020-12-11
 Baby       | 001*****33         | 2025-12-11
(3 rows)

psql:sql/demo_walkthrough.sql:106: ERROR:  permission denied for table passenger
```

## Step 9. Analyst: aggregated numbers, no personal data

Analysts get aggregates and an anonymised passenger view (age bands). Personal columns such as `email` are closed.

```text
 trip_type | tickets |  gross_rial   
-----------+---------+---------------
 flight    |   36299 | 1701287930000
 train     |   18212 |  204372570000
 bus       |   28871 |  177204520000
(3 rows)

 age_band | count 
----------+-------
 12-29    |  9084
 30-49    | 14967
 50+      | 16557
 under 12 |  7047
(4 rows)

psql:sql/demo_walkthrough.sql:116: ERROR:  permission denied for table app_user
```

## Step 10. Scheduler and DBA: reconciliation and the audit trail

The scheduler's reconciliation finds no wallet out of balance, and the DBA reads the **audit trail** of the booking: INSERT, two UPDATEs and the final confirmation, each with the acting user id.

```text
 wallets_out_of_balance 
------------------------
                      0
(1 row)

    at    | action | from_status | to_status | actor_id 
----------+--------+-------------+-----------+----------
 19:07:32 | INSERT | (null)      | pending   |    20018
 19:07:32 | UPDATE | pending     | pending   |    20018
 19:07:32 | UPDATE | pending     | pending   |    20018
 19:07:32 | UPDATE | pending     | confirmed |    20018
(4 rows)
```
