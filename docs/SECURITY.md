# Security and administration (Stage 8)

## 1. What we defend against
| Threat | Defence | Proven by |
|---|---|---|
| A bug or SQL injection in the API reads other customers' data | Row-Level Security: `app_api` sees only rows of `app.user_id`; **no `app.user_id` = zero rows** (fail closed) | `test_security.py` section 1 |
| A stolen API credential tries to change money or tickets | `app_api` has **no write privilege on tables**; it can only call `api.*` functions | refused UPDATE/INSERT/DELETE tests |
| One user acts on behalf of another | `api.*` functions take the user from `app.user_id`, never from a parameter | B cannot pay/cancel A's booking |
| Insider (support / analyst) reads secrets | column privileges (no `password_hash`, no email for analysts), masked and anonymised views, no access to message bodies / audit | support + analyst sections |
| Money is edited directly | trigger: balance changes only inside `wallet_apply()`; ledger and audit log are append-only; no hard delete of booking/ticket/payment/refund | "integrity guards" section (holds even for a superuser) |
| Database dump leaks passwords | bcrypt (cost 12) done inside the database; plaintext never stored | hash test, globals dump check |
| Password guessing | 5 failures in 15 min lock the account; unknown email costs the same time as a wrong password | lock-out test |
| Search-path hijack of SECURITY DEFINER functions | every definer function pins `search_path = public, pg_temp` | hygiene test |
| Runaway queries / connection exhaustion | per-role `statement_timeout`, `lock_timeout`, `CONNECTION LIMIT` | hygiene test |

## 2. Roles
| Role | Purpose | Can | Cannot |
|---|---|---|---|
| `ticketing_owner` (NOLOGIN) | owns every object; definer functions run as it | everything on the schema | log in; is not a superuser |
| `app_api` | the web/mobile backend | read own rows; `api.*` functions; edit own profile/passengers; insert own review/support case | any write to tickets, payments, wallets; read `password_hash`, audit, coupons table; call `public.*` internals |
| `support_agent` | support desk | read all bookings/payments/wallets, masked passengers; update case status; answer cases; `api.staff_cancel_ticket` | read `password_hash` or raw national id; change bookings; read audit |
| `analyst` | BI / reporting | read-only analytics tables and views | any personal data (email, phone, names, gateway refs, message bodies, wallet balances) |
| `payment_gateway` | bank callback service | `confirm_gateway_payment`, `wallet_deposit` | read any table |
| `scheduler` | cron jobs | `expire_pending_bookings`, `refresh_sales_report`, `check_wallet_integrity` | read any table |
| `db_admin` | DBA | member of owner role (bypasses RLS, sees audit) | is not a superuser |

## 3. Deployment checklist
1. `ALTER ROLE app_api PASSWORD '...'` for every role (the scripts never contain passwords).
2. `pg_hba.conf`: `hostssl ... scram-sha-256` only; `ssl = on`; do not listen on public interfaces.
3. **Connection pooling:** if the pool is in transaction mode, set the identity with
   `SELECT set_config('app.user_id', '42', true)` (transaction-local) at the start of each
   transaction. A session-level setting would leak one user's identity to the next request.
4. Schedule: `expire_pending_bookings()` every minute, `refresh_sales_report()` every 15 min,
   `check_wallet_integrity()` nightly (must return 0 rows), and the backup drill weekly.
5. Re-run `security.sql` after adding functions or tables (it is idempotent).

## 4. Backup and recovery
* Executed and tested: `backup_restore_test.sh` (logical backup, restore into a new database,
  identical row counts and money checksums, RLS/grants/triggers preserved, 29 data rules pass,
  single-table recovery after an accident).
* **Not executed here:** point-in-time recovery. It needs WAL archiving and a restart of the server:
  ```
  wal_level = replica
  archive_mode = on
  archive_command = 'test ! -f /backup/wal/%f && cp %p /backup/wal/%f'
  ```
  plus a periodic `pg_basebackup`; recovery uses `restore_command` and `recovery_target_time`.
  Logical backups restore to the moment of the dump only.

## 5. Known limitations (say these in the report)
* The database trusts the API to set `app.user_id` honestly. RLS protects against bugs and injection,
  not against a fully compromised API server that can set any id.
* Without a user filter, the customer policy on `ticket` costs a scan of the table (~140 ms for 105k
  rows). Real API queries always filter by `booking_id` and stay fast (tested). A `user_id` column
  copied into `ticket` would make it index-only at the price of denormalisation.
* National ids and passport numbers are stored in clear text (masked only on output). Column
  encryption would need key management that is outside this project.
* Lock-out can be abused to lock a victim out; a production system adds per-IP limits and e-mail unlock.
* No hard deletes means a "right to erasure" must be implemented as anonymisation of the user row.
* TLS, disk encryption, secret storage and network firewalling are infrastructure, not database, work.
