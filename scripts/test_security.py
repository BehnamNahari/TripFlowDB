import argparse, sys
import psycopg

ap = argparse.ArgumentParser()
ap.add_argument("--db", default="ticketing")
ap.add_argument("--host", default="127.0.0.1")
args = ap.parse_args()

COPY_DB = args.db + "_sectest"
PW = "Test-only-pw-1"
ROLES = ["app_api", "support_agent", "analyst", "payment_gateway", "scheduler", "db_admin"]
results = []

def check(label, cond, detail=""):
    results.append((bool(cond), label, detail))
    print(("PASS  " if cond else "FAIL  ") + label + (f"   [{detail}]" if (detail and not cond) else ""))

def refused(label, conn, sql, params=None, sqlstate=None, contains=None):
    """the statement MUST fail, with the expected reason"""
    try:
        conn.execute(sql, params)
    except psycopg.Error as e:
        msg = e.diag.message_primary or str(e)
        ok = (sqlstate is None or e.sqlstate == sqlstate) and (contains is None or contains in msg)
        check(label, ok, f"{e.sqlstate}: {msg}")
        return
    check(label, False, "statement was ALLOWED")

def allowed(label, conn, sql, params=None):
    try:
        cur = conn.execute(sql, params)
        rows = cur.fetchall() if cur.description else []
        check(label, True); return rows
    except psycopg.Error as e:
        check(label, False, f"{e.sqlstate}: {e.diag.message_primary}"); return None

def one(conn, sql, params=None):
    return conn.execute(sql, params).fetchone()[0]

def login(role, uid=None, db=COPY_DB):
    c = psycopg.connect(host=args.host, dbname=db, user=role, password=PW, autocommit=True)
    if uid is not None: c.execute("SELECT set_config('app.user_id', %s, false)", (str(uid),))
    return c

# ---------------------------------------------------------------- setup
adm = psycopg.connect(dbname="postgres", autocommit=True)
adm.execute(f"DROP DATABASE IF EXISTS {COPY_DB}")
adm.execute(f"CREATE DATABASE {COPY_DB} TEMPLATE {args.db}")
for r in ROLES: adm.execute(f"ALTER ROLE {r} PASSWORD '{PW}'")
S = psycopg.connect(dbname=COPY_DB, autocommit=True)            # superuser view of the copy

try:
    A, B = [r[0] for r in S.execute("""
        SELECT b.user_id FROM booking b JOIN app_user u USING (user_id)
         WHERE u.status = 'active' AND u.user_id <= 20000
         GROUP BY b.user_id
        HAVING count(*) BETWEEN 3 AND 40 AND (SELECT count(*) FROM passenger p WHERE p.owner_user_id = b.user_id) >= 2
         ORDER BY b.user_id LIMIT 2""").fetchall()]
    SUP = one(S, "SELECT ur.user_id FROM user_role ur JOIN role r USING (role_id) WHERE r.name = 'support' ORDER BY 1 LIMIT 1")
    trip, klass = S.execute("""
        SELECT a.trip_id, a.seat_class_id FROM v_trip_availability a JOIN trip t USING (trip_id)
         WHERE t.status = 'scheduled' AND t.departure_time > now() + interval '3 days' AND a.available_seats >= 6
         ORDER BY a.trip_id LIMIT 1""").fetchone()
    pa = [r[0] for r in S.execute("SELECT passenger_id FROM passenger WHERE owner_user_id = %s ORDER BY 1 LIMIT 2", (A,))]
    pb = one(S, "SELECT passenger_id FROM passenger WHERE owner_user_id = %s ORDER BY 1 LIMIT 1", (B,))
    items = '[' + ",".join(f'{{"passenger_id":{p},"seat_class_id":{klass}}}' for p in pa) + ']'
    print(f"customers A={A} B={B}, support={SUP}, trip={trip}\n")

    # ------------------------------------------------------------ 1. customers (app_api)
    print("== app_api (customer-facing service) ==")
    api = login("app_api", A)
    mine = one(S, "SELECT count(*) FROM booking WHERE user_id = %s", (A,))
    check("RLS: sees exactly its own bookings", one(api, "SELECT count(*) FROM booking") == mine and mine > 0, f"{mine}")
    check("RLS: asking for another user's bookings returns 0 rows", one(api, "SELECT count(*) FROM booking WHERE user_id = %s", (B,)) == 0)
    check("RLS chain: tickets/payments only of own bookings",
          one(api, "SELECT count(*) FROM ticket") == one(S, "SELECT count(*) FROM ticket t JOIN booking b USING (booking_id) WHERE b.user_id = %s", (A,)))
    import time
    bk = one(S, "SELECT booking_id FROM booking WHERE user_id = %s ORDER BY booking_id LIMIT 1", (A,))
    t0 = time.perf_counter()
    rows_t = api.execute("SELECT ticket_id FROM ticket WHERE booking_id = %s", (bk,)).fetchall()
    api.execute("SELECT b.booking_id, count(t.ticket_id) FROM booking b JOIN ticket t USING (booking_id) GROUP BY 1 ORDER BY 1 DESC LIMIT 10").fetchall()
    ms = (time.perf_counter() - t0) * 1000
    check("typical API queries (tickets of one booking, my bookings list) stay fast under RLS", len(rows_t) >= 1 and ms < 500, f"{ms:.0f} ms")
    check("RLS: sees only its own user row", one(api, "SELECT count(*) FROM app_user") == 1)
    check("RLS: sees only its own passengers", one(api, "SELECT count(*) FROM passenger") == one(S, "SELECT count(*) FROM passenger WHERE owner_user_id = %s", (A,)))
    nouser = login("app_api")
    check("fail closed: no app.user_id -> 0 bookings, 0 tickets, 0 wallets",
          one(nouser, "SELECT count(*) FROM booking") == 0 and one(nouser, "SELECT count(*) FROM ticket") == 0 and one(nouser, "SELECT count(*) FROM wallet") == 0)
    refused("cannot read password_hash (column privilege)", api, "SELECT password_hash FROM app_user", sqlstate="42501")
    refused("cannot read audit_log", api, "SELECT count(*) FROM audit_log", sqlstate="42501")
    refused("cannot read coupon codes directly", api, "SELECT code FROM coupon", sqlstate="42501")
    refused("cannot read login_attempt", api, "SELECT * FROM login_attempt", sqlstate="42501")
    refused("cannot UPDATE wallet balance", api, "UPDATE wallet SET balance = balance + 1000000", sqlstate="42501")
    refused("cannot INSERT tickets directly", api, "INSERT INTO ticket (booking_id) VALUES (1)", sqlstate="42501")
    refused("cannot DELETE bookings", api, "DELETE FROM booking", sqlstate="42501")
    refused("cannot promote itself (column privilege on status)", api, "UPDATE app_user SET status = 'deleted' WHERE user_id = %s", (A,), sqlstate="42501")
    cur = api.execute("UPDATE app_user SET first_name = 'Renamed' WHERE user_id = %s", (B,))
    check("UPDATE on another user's row touches 0 rows (RLS)", cur.rowcount == 0)
    cur = api.execute("UPDATE app_user SET first_name = 'Renamed' WHERE user_id = %s", (A,))
    check("can edit its own profile", cur.rowcount == 1)
    refused("cannot add a passenger to someone else (RLS WITH CHECK)", api,
            "INSERT INTO passenger (owner_user_id, first_name, last_name, national_id, birth_date, gender) VALUES (%s,'x','y','1234567890','1990-01-01','male')", (B,), sqlstate="42501")
    allowed("can add its own passenger", api,
            "INSERT INTO passenger (owner_user_id, first_name, last_name, national_id, birth_date, gender) VALUES (%s,'x','y','1234567890','1990-01-01','male')", (A,))
    refused("cannot call internal wallet_deposit", api, "SELECT public.wallet_deposit(%s, 1000)", (A,), sqlstate="42501")
    refused("cannot call internal wallet_apply", api, "SELECT public.wallet_apply(%s,'deposit',1000)", (A,), sqlstate="42501")
    refused("cannot bypass api.* by calling public.create_booking", api, "SELECT public.create_booking(%s,%s,%s::jsonb)", (A, trip, items), sqlstate="42501")
    refused("cannot confirm a gateway payment itself", api, "SELECT public.confirm_gateway_payment(1,'x',true)", sqlstate="42501")

    b1 = one(api, "SELECT api.create_booking(%s, %s::jsonb)", (trip, items))
    check("api.create_booking works for the logged-in user", one(S, "SELECT user_id FROM booking WHERE booking_id = %s", (b1,)) == A)
    refused("api.create_booking without app.user_id -> NO_ACTOR", nouser, "SELECT api.create_booking(%s, %s::jsonb)", (trip, items), contains="NO_ACTOR")
    apib = login("app_api", B)
    refused("cannot book with another user's passenger", apib, "SELECT api.create_booking(%s, %s::jsonb)",
            (trip, f'[{{"passenger_id":{pa[0]},"seat_class_id":{klass}}}]'), contains="PASSENGER_NOT_OWNED")
    refused("B cannot pay A's booking", apib, "SELECT api.pay_booking(%s, 0)", (b1,), contains="BOOKING_NOT_FOUND")
    refused("B cannot cancel A's pending booking", apib, "SELECT api.cancel_pending_booking(%s)", (b1,), contains="BOOKING_NOT_FOUND")
    refused("unknown coupon is rejected", api, "SELECT api.apply_coupon(%s, 'NO-SUCH-CODE')", (b1,), contains="COUPON_INVALID")

    total = one(api, "SELECT total_amount FROM booking WHERE booking_id = %s", (b1,))
    gw = login("payment_gateway")
    allowed("payment_gateway can credit the wallet (top-up confirmed by the bank)", gw, "SELECT public.wallet_deposit(%s, %s)", (A, total))
    check("api.pay_booking pays fully from the wallet", one(api, "SELECT api.pay_booking(%s, %s)", (b1, total)) is None
          and one(S, "SELECT status FROM booking WHERE booking_id = %s", (b1,)) == "confirmed")
    tk = one(S, "SELECT ticket_id FROM ticket WHERE booking_id = %s AND status = 'issued' ORDER BY ticket_id LIMIT 1", (b1,))
    refused("B cannot cancel A's ticket (FORBIDDEN)", apib, "SELECT api.cancel_ticket(%s)", (tk,), contains="FORBIDDEN")

    sup = login("support_agent", SUP)
    rid = one(sup, "SELECT api.staff_cancel_ticket(%s)", (tk,))
    check("support_agent can cancel on behalf of a customer", rid is not None and one(S, "SELECT status FROM ticket WHERE ticket_id = %s", (tk,)) in ("refunded", "cancelled"))

    b2 = one(api, "SELECT api.create_booking(%s, %s::jsonb)", (trip, f'[{{"passenger_id":{pa[0]},"seat_class_id":{klass}}}]'))
    pid = one(api, "SELECT api.pay_booking(%s, 0)", (b2,))
    check("api.pay_booking returns a gateway payment when wallet is not used", pid is not None)
    check("payment_gateway confirms it -> booking confirmed", one(gw, "SELECT public.confirm_gateway_payment(%s, 'BNK-SEC-1', true)", (pid,)) is True
          and one(S, "SELECT status FROM booking WHERE booking_id = %s", (b2,)) == "confirmed")

    # ------------------------------------------------------------ registration and login
    print("\n== registration, password hashing, lock-out ==")
    nid = one(api, "SELECT api.register_user('sectest1@example.com','09990000001','S3cretPass!','Test','User')")
    h = one(S, "SELECT password_hash FROM app_user WHERE user_id = %s", (nid,))
    check("password stored as a bcrypt hash, never plaintext", h.startswith("$2") and "S3cretPass!" not in h and len(h) == 60, h[:12])
    check("wallet and customer role are created automatically for the new user",
          one(S, "SELECT count(*) FROM wallet WHERE user_id = %s", (nid,)) == 1 and one(S, "SELECT count(*) FROM user_role WHERE user_id = %s", (nid,)) == 1)
    refused("duplicate email is rejected", api, "SELECT api.register_user('SecTest1@Example.com','09990000002','S3cretPass!','T','U')", contains="EMAIL_OR_PHONE_TAKEN")
    refused("weak password is rejected", api, "SELECT api.register_user('x@example.com','09990000003','short','T','U')", contains="WEAK_PASSWORD")
    check("login with the right password returns the user id", one(api, "SELECT api.login('sectest1@example.com','S3cretPass!')") == nid)
    check("login with a wrong password returns NULL", one(api, "SELECT api.login('sectest1@example.com','wrong-password')") is None)
    check("unknown email also returns NULL (no user enumeration)", one(api, "SELECT api.login('nobody@example.com','whatever123')") is None)
    for _ in range(4): api.execute("SELECT api.login('sectest1@example.com','bad-guess')")
    refused("5 failures lock the account, even for the right password", api, "SELECT api.login('sectest1@example.com','S3cretPass!')", contains="ACCOUNT_LOCKED")

    # ------------------------------------------------------------ 2. support
    print("\n== support_agent ==")
    check("sees ALL bookings", one(sup, "SELECT count(*) FROM booking") == one(S, "SELECT count(*) FROM booking"))
    refused("cannot read password_hash", sup, "SELECT password_hash FROM app_user", sqlstate="42501")
    refused("cannot read raw national_id", sup, "SELECT national_id FROM passenger", sqlstate="42501")
    m = sup.execute("SELECT passenger_id, national_id_masked FROM v_passenger_masked WHERE national_id_masked IS NOT NULL LIMIT 1").fetchone()
    real = one(S, "SELECT national_id FROM passenger WHERE passenger_id = %s", (m[0],))
    check("masked view hides the middle of the national id", "*****" in m[1] and m[1] != real and m[1][:3] == real[:3] and m[1][-2:] == real[-2:], f"{m[1]} vs {real}")
    refused("cannot modify bookings", sup, "UPDATE booking SET status = 'confirmed'", sqlstate="42501")
    refused("cannot read audit_log", sup, "SELECT count(*) FROM audit_log", sqlstate="42501")
    refused("cannot call public.create_booking", sup, "SELECT public.create_booking(1,1,'[]'::jsonb)", sqlstate="42501")
    case = one(S, "SELECT case_id FROM support_case ORDER BY case_id LIMIT 1")
    check("can update case status", sup.execute("UPDATE support_case SET status = 'in_progress' WHERE case_id = %s", (case,)).rowcount == 1)
    refused("cannot rewrite a case subject (column privilege)", sup, "UPDATE support_case SET subject = 'x' WHERE case_id = %s", (case,), sqlstate="42501")
    allowed("can answer a case as itself", sup, "INSERT INTO support_message (case_id, sender_id, body) VALUES (%s, %s, 'hello')", (case, SUP))
    refused("cannot post a message pretending to be someone else", sup, "INSERT INTO support_message (case_id, sender_id, body) VALUES (%s, %s, 'fake')", (case, A), sqlstate="42501")

    # ------------------------------------------------------------ 3. analyst
    print("\n== analyst ==")
    an = login("analyst")
    refused("cannot read email (column privilege)", an, "SELECT email FROM app_user", sqlstate="42501")
    allowed("can read pseudonymous user columns", an, "SELECT user_id, status FROM app_user LIMIT 1")
    check("can analyse tickets", one(an, "SELECT count(*) FROM ticket") > 0)
    allowed("can read the sales materialized view", an, "SELECT count(*) FROM mv_daily_sales")
    refused("cannot read message bodies", an, "SELECT body FROM support_message", sqlstate="42501")
    refused("cannot read gateway references", an, "SELECT gateway_ref FROM payment", sqlstate="42501")
    allowed("can read payment amounts", an, "SELECT sum(amount) FROM payment WHERE status = 'success'")
    allowed("anonymous passenger view works", an, "SELECT age_band, gender FROM v_passenger_anonymous LIMIT 1")
    refused("cannot see masked passenger view (still personal)", an, "SELECT * FROM v_passenger_masked", sqlstate="42501")
    refused("cannot read wallet balances", an, "SELECT balance FROM wallet", sqlstate="42501")
    refused("read-only: UPDATE refused", an, "UPDATE booking SET status = 'confirmed'", sqlstate="42501")

    # ------------------------------------------------------------ 4. machines and DBA
    print("\n== payment_gateway, scheduler, db_admin ==")
    refused("payment_gateway cannot read tables", gw, "SELECT count(*) FROM booking", sqlstate="42501")
    sch = login("scheduler")
    n = one(sch, "SELECT public.expire_pending_bookings()")
    check("scheduler can run the expiry job", n >= 0, str(n))
    check("scheduler: wallet reconciliation finds 0 mismatches", one(sch, "SELECT count(*) FROM public.check_wallet_integrity()") == 0)
    refused("scheduler cannot read tables", sch, "SELECT count(*) FROM booking", sqlstate="42501")
    dba = login("db_admin")
    check("db_admin sees everything (owner bypasses RLS)", one(dba, "SELECT count(*) FROM booking") == one(S, "SELECT count(*) FROM booking")
          and one(dba, "SELECT count(*) FROM audit_log") > 0)
    check("db_admin is NOT a superuser", one(S, "SELECT rolsuper FROM pg_roles WHERE rolname = 'db_admin'") is False)

    # ------------------------------------------------------------ 5. integrity even for the owner / superuser
    print("\n== integrity guards (hold even against a superuser) ==")
    refused("ledger rows cannot be edited", S, "UPDATE wallet_transaction SET amount = amount + 1 WHERE tx_id = (SELECT min(tx_id) FROM wallet_transaction)", contains="APPEND_ONLY")
    refused("ledger rows cannot be deleted", S, "DELETE FROM wallet_transaction WHERE tx_id = (SELECT min(tx_id) FROM wallet_transaction)", contains="APPEND_ONLY")
    refused("audit_log cannot be edited", S, "UPDATE audit_log SET action = 'INSERT'", contains="APPEND_ONLY")
    refused("audit_log cannot be deleted", S, "DELETE FROM audit_log", contains="APPEND_ONLY")
    refused("wallet balance cannot be changed directly", S, "UPDATE wallet SET balance = balance + 1 WHERE user_id = %s", (A,), contains="WALLET_DIRECT_UPDATE")
    refused("wallets cannot be deleted", S, "DELETE FROM wallet WHERE user_id = %s", (A,), contains="WALLET_IMMUTABLE")
    refused("bookings cannot be hard-deleted", S, "DELETE FROM booking WHERE booking_id = %s", (b1,), contains="NO_HARD_DELETE")
    refused("tickets cannot be hard-deleted", S, "DELETE FROM ticket WHERE ticket_id = %s", (tk,), contains="NO_HARD_DELETE")
    check("wallet and ledger are still consistent after all the above", one(S, "SELECT count(*) FROM check_wallet_integrity()") == 0)

    # ------------------------------------------------------------ 6. hygiene
    print("\n== configuration hygiene ==")
    check("none of our roles is superuser or BYPASSRLS",
          one(S, "SELECT count(*) FROM pg_roles WHERE rolname = ANY(%s) AND (rolsuper OR rolbypassrls OR rolcreaterole OR rolcreatedb)", (ROLES + ["ticketing_owner"],)) == 0)
    check("RLS is enabled on all 12 personal/financial tables",
          one(S, "SELECT count(*) FROM pg_class WHERE relname = ANY(%s) AND relrowsecurity", (["app_user","passenger","booking","ticket","payment","refund","coupon_usage","wallet","wallet_transaction","review","support_case","support_message"],)) == 12)
    check("every SECURITY DEFINER function pins its search_path",
          one(S, """SELECT count(*) FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
                     WHERE p.prosecdef AND n.nspname IN ('public','api')
                       AND NOT EXISTS (SELECT 1 FROM unnest(COALESCE(p.proconfig, '{}')) c WHERE c LIKE 'search_path=%')""") == 0)
    check("PUBLIC lock-down: analyst/app_api cannot execute core functions",
          not one(S, "SELECT has_function_privilege('analyst','public.create_booking(bigint,bigint,jsonb)','EXECUTE')")
          and not one(S, "SELECT has_function_privilege('app_api','public.wallet_apply(bigint,text,numeric,bigint,bigint)','EXECUTE')"))
    check("app_api: statement_timeout=5s and connection limit set",
          one(api, "SHOW statement_timeout") == "5s" and one(S, "SELECT rolconnlimit FROM pg_roles WHERE rolname='app_api'") == 50)
    check("owner of the tables is ticketing_owner (not postgres)",
          one(S, "SELECT count(*) FROM pg_tables WHERE schemaname='public' AND tablename IN ('booking','ticket','wallet') AND tableowner='ticketing_owner'") == 3)
finally:
    for c in [S]:
        try: c.close()
        except Exception: pass
    import gc; gc.collect()
    adm.execute(f"DROP DATABASE IF EXISTS {COPY_DB} WITH (FORCE)")
    for r in ROLES: adm.execute(f"ALTER ROLE {r} PASSWORD NULL")

bad = [r for r in results if not r[0]]
print(f"\n{len(results) - len(bad)} passed, {len(bad)} failed")
sys.exit(1 if bad else 0)
