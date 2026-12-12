# Testing

The suites can be run from a clean server with `bash scripts/rebuild_all.sh`.
The latest local run used a freshly created database on Windows 11 Pro (build 26200), PostgreSQL 18.6 and Python 3.11.0. Data, business-rule, security and concurrency checks passed; the backup script has one false-positive assertion.

| Suite | File | Checks | What it proves |
|---|---|---:|---|
| Data integrity | `sql/verify_data.sql` | **29 rules**, each counting violations over the whole database | Seats are never double-sold; money balances (wallet vs. ledger, payments vs. totals); refunds follow the formula and the policy table; coupons, reviews, categories and prices obey the rules; the data dictionary is complete. |
| Business rules | `sql/test_logic.sql` | **50** | Every rule BR1..BR13 and the error paths, in one transaction that is rolled back (the database stays clean). Includes regression tests for bugs found earlier. |
| Security | `scripts/test_security.py` | **86** | Logs in as the **real roles over TCP with passwords** against the local database: Row-Level Security, column privileges, masked views, refused writes, refused internal functions, password hashing, lock-out, append-only guards (even against a superuser), role hygiene. Each refusal checks the exact error so a test cannot pass for the wrong reason. |
| Concurrency | `scripts/concurrency_test.sh` | **10** | 12 sessions fight for one seat (exactly 1 wins); 25 sessions book a 10-seat flight (exactly 10 win, 10 distinct seats, 15 are told it is sold out); two payments race for one wallet balance (exactly 1 succeeds, balance 0). All sessions are released at the same instant by an advisory-lock barrier. |
| Backup drill | `scripts/backup_restore_test.sh` | **13/14** | Backup and restore completed; row counts, money checksums, RLS, grants, guard triggers, all 29 rules, wallet reconciliation and single-table recovery passed. The remaining check uses a grep that counts PostgreSQL's SCRAM password hash for `postgres` as if it were plaintext. Git Bash also lacks `bc`, so timing output is unavailable; this does not affect the restore checks. |
| Demo | `sql/demo_walkthrough.sql` | runs to the end | The whole customer journey plus what each role can and cannot do (see `WALKTHROUGH.md`). |

## Run

```bash
bash scripts/rebuild_all.sh                 # everything, in a throw-away database
make test                                   # the suites against an existing database (DB=ticketing)
psql -d ticketing -f sql/verify_data.sql    # only the 29 integrity rules
```

## How test failures shaped the project

Testing found real defects, and each one now has a regression test:

| Found by | Defect | Fix |
|---|---|---|
| expiry test in `test_logic.sql` | A `CHECK` demanded a bank reference for every non-initiated gateway payment, but an abandoned payment that expired never reached the bank | Only **successful** gateway payments need `gateway_ref` |
| verify rule 20 on 105k generated tickets | `passenger_category_at` compared `age()` with `interval '2 years'`; PostgreSQL treats a month as 30 days, so "1 year 11 months 30 days" equalled "2 years" and an infant became a child one day early | `date_part('year', age(...))` (completed years) + a boundary regression test |
| re-applying `logic.sql` | Not idempotent (`CREATE TRIGGER` without `DROP`) | `DROP ... IF EXISTS` before every trigger / materialized view |
| first `test_security.py` run | After `REVOKE ... ON SCHEMA public FROM PUBLIC` the **owner** lost access to its own schema, so every `SECURITY DEFINER` function failed to find its tables | `GRANT USAGE, CREATE ON SCHEMA public TO ticketing_owner` |
| scheduler test | `check_wallet_integrity()` ran with the caller's rights | `SECURITY DEFINER` |
| tests on a populated database | Two tests assumed an empty database (fixed city names; "exactly one expirable booking") | Unique test names; compare with the count that is really expirable |
