set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"; cd "$ROOT"
DB=${DB:-ticketing_rebuild}
export PGOPTIONS="-c client_min_messages=warning"
FAILS=0
step()  { printf "\n=== %s ===\n" "$*"; }
count() { grep -oE "$1" | sort | uniq -c | tr -s ' ' | tr '\n' ' '; }
fail()  { echo "   ^^^ FAILED"; FAILS=$((FAILS+1)); }

dropdb --if-exists "$DB" 2>/dev/null; createdb "$DB" || exit 1
for f in schema logic optimize security comments; do
    step "load sql/$f.sql"
    psql -X -q -d "$DB" -v ON_ERROR_STOP=1 -f "sql/$f.sql" 2>&1 | grep -v NOTICE
    [ "${PIPESTATUS[0]}" -eq 0 ] || { echo "FAILED: $f.sql"; exit 1; }
done

step "generate_data.py (bulk load + API phase)"
python3 scripts/generate_data.py --dsn "dbname=$DB" --scale 1.0 --api-bookings 400 | grep -E " booking | ticket |loaded in|rejected|Done"
[ "${PIPESTATUS[0]}" -eq 0 ] || fail

step "verify_data.sql (expect 29 PASS)"
R=$(psql -X -d "$DB" -f sql/verify_data.sql 2>&1 | count '^ (PASS|FAIL)'); echo "$R"; [[ "$R" == *FAIL* ]] && fail

step "test_logic.sql (expect 50 PASS)"
R=$(psql -X -d "$DB" -f sql/test_logic.sql 2>&1 | count '(PASS|FAIL) '); echo "$R"; [[ "$R" == *FAIL* ]] && fail

step "demo_walkthrough.sql (must run to the end)"
psql -X -d "$DB" -f sql/demo_walkthrough.sql >/tmp/demo_$$.txt 2>&1
grep -q "Demo finished" /tmp/demo_$$.txt && echo "demo finished" || fail
mkdir -p docs; cp /tmp/demo_$$.txt docs/walkthrough_output.txt 2>/dev/null; rm -f /tmp/demo_$$.txt

step "test_security.py"
python3 scripts/test_security.py --db "$DB" | tail -1; [ "${PIPESTATUS[0]}" -eq 0 ] || fail

step "backup_restore_test.sh"
bash scripts/backup_restore_test.sh "$DB" | grep -E "FAIL|PASSED|FAILED"; [ "${PIPESTATUS[0]}" -eq 0 ] || fail

step "concurrency_test.sh (own throw-away database)"
bash scripts/concurrency_test.sh | grep -E "FAIL|ALL CONCURRENCY|CHECK"; [ "${PIPESTATUS[0]}" -eq 0 ] || fail

if [ "${DOCS:-0}" = "1" ]; then
    step "make_docs.py (ERD + data dictionary from the fresh database)"
    python3 scripts/make_docs.py --dsn "dbname=$DB" || fail
fi

[ "${KEEP:-0}" = "1" ] || dropdb --if-exists "$DB"
echo
if [ "$FAILS" -eq 0 ]; then echo "EVERYTHING PASSED FROM A CLEAN REBUILD"; else echo "$FAILS STEP(S) FAILED"; exit 1; fi
