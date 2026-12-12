set -uo pipefail
DB=${1:-ticketing}; R="${DB}_restored"
DIR="$(cd "$(dirname "$0")" && pwd)"; SQL="$DIR/../sql"
TMP=$(mktemp -d); DUMP="$TMP/$DB.dump"
FAILS=0
ok()   { echo "PASS  $1"; }
bad()  { echo "FAIL  $1  [$2]"; FAILS=$((FAILS+1)); }
check(){ if [ "$2" = "$3" ]; then ok "$1"; else bad "$1" "expected: $2 | got: $3"; fi; }
Q()    { psql -X -At -d "$1" -c "$2"; }

counts() {   # one line per table: name=count
    local db=$1
    local sql
    sql=$(psql -X -At -d "$db" -c "SELECT string_agg(format('SELECT %L, count(*) FROM %I', tablename, tablename), ' UNION ALL ' ORDER BY tablename)
                                      FROM pg_tables WHERE schemaname='public'")
    psql -X -At -d "$db" -c "$sql" | sort
}
money() { Q "$1" "SELECT (SELECT sum(balance) FROM wallet)||'/'||(SELECT sum(amount) FROM wallet_transaction)||'/'||(SELECT sum(amount) FROM payment WHERE status='success')||'/'||(SELECT sum(refund_amount) FROM refund)"; }

echo "== 1. backup =="
t0=$(date +%s.%N)
pg_dump -Fc -f "$DUMP" "$DB" || { echo "pg_dump failed"; exit 1; }
t1=$(date +%s.%N)
pg_dumpall --globals-only > "$TMP/globals.sql"
printf "   dump: %s in %.1fs  | database size: %s\n" "$(du -h "$DUMP" | cut -f1)" "$(echo "$t1 - $t0" | bc)" "$(Q "$DB" "SELECT pg_size_pretty(pg_database_size('$DB'))")"
check "role definitions are in the globals backup (app_api, analyst, ...)" "6" "$(grep -cE 'CREATE ROLE (app_api|support_agent|analyst|payment_gateway|scheduler|db_admin);' "$TMP/globals.sql")"
check "no plaintext password in the globals backup" "0" "$(grep -c 'PASSWORD .[A-Za-z0-9]' "$TMP/globals.sql" | tr -d ' ')"

echo "== 2. restore into a new database =="
dropdb --if-exists "$R"; createdb "$R"
t2=$(date +%s.%N)
pg_restore -d "$R" --exit-on-error "$DUMP" 2>"$TMP/restore.err"
rc=$?
t3=$(date +%s.%N)
printf "   restore finished in %.1fs\n" "$(echo "$t3 - $t2" | bc)"
check "pg_restore exit code" "0" "$rc"

echo "== 3. identical content =="
diff <(counts "$DB") <(counts "$R") >/dev/null; check "row count of every table is identical" "0" "$?"
check "money checksums (wallets / ledger / payments / refunds) are identical" "$(money "$DB")" "$(money "$R")"

echo "== 4. security and integrity survived =="
check "RLS policies restored" "$(Q "$DB" "SELECT count(*) FROM pg_policies")" "$(Q "$R" "SELECT count(*) FROM pg_policies")"
check "RLS flags restored" "$(Q "$DB" "SELECT count(*) FROM pg_class WHERE relrowsecurity")" "$(Q "$R" "SELECT count(*) FROM pg_class WHERE relrowsecurity")"
check "analyst still cannot read email" "f" "$(Q "$R" "SELECT has_column_privilege('analyst','app_user','email','SELECT')")"
check "app_api still cannot update wallet" "f" "$(Q "$R" "SELECT has_table_privilege('app_api','wallet','UPDATE')")"
check "guard triggers restored (wallet, ledger, audit)" "3" "$(Q "$R" "SELECT count(DISTINCT tgname) FROM pg_trigger WHERE tgname IN ('trg_wallet_guard','trg_ledger_append_only','trg_audit_append_only') AND NOT tgisinternal")"
check "all 29 data-integrity rules pass on the restored copy" "29" "$(psql -X -d "$R" -f "$SQL/verify_data.sql" 2>&1 | grep -cE '^ PASS')"
check "wallet reconciliation finds 0 mismatches" "0" "$(Q "$R" "SELECT count(*) FROM check_wallet_integrity()")"

echo "== 5. disaster drill: somebody empties support_message =="
before=$(Q "$R" "SELECT count(*)||'/'||md5(string_agg(message_id::text||body, ',' ORDER BY message_id)) FROM support_message")
Q "$R" "TRUNCATE support_message" >/dev/null
check "accident is visible (table is empty)" "0" "$(Q "$R" "SELECT count(*) FROM support_message")"
pg_restore -d "$R" --data-only -t support_message "$DUMP" 2>>"$TMP/restore.err"
after=$(Q "$R" "SELECT count(*)||'/'||md5(string_agg(message_id::text||body, ',' ORDER BY message_id)) FROM support_message")
check "single-table restore brings back every row, byte for byte (md5)" "$before" "$after"

dropdb --if-exists "$R"; rm -rf "$TMP"
echo
if [ "$FAILS" -eq 0 ]; then echo "BACKUP/RESTORE DRILL PASSED"; else echo "$FAILS CHECK(S) FAILED"; exit 1; fi
