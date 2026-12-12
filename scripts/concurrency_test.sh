set -u
export PGOPTIONS="-c client_min_messages=warning"
DB=ticketing_cc
DIR="$(cd "$(dirname "$0")" && pwd)/../sql"
PSQL="psql -X -q -At -d $DB"
FAILS=0

dropdb --if-exists $DB 2>/dev/null; createdb $DB || exit 1
$PSQL -v ON_ERROR_STOP=1 -f "$DIR/schema.sql" >/dev/null || exit 1
$PSQL -v ON_ERROR_STOP=1 -f "$DIR/logic.sql"  >/dev/null || exit 1

check() {   # label, expected, actual
    if [ "$2" = "$3" ]; then echo "PASS  $1 (expected $2, got $3)"
    else echo "FAIL  $1 (expected $2, got $3)"; FAILS=$((FAILS+1)); fi
}

# fire N copies of a SQL statement simultaneously; results go to $OUT/<i>.txt
fire() {    # N, statement
    local n=$1 stmt=$2
    OUT=$(mktemp -d)
    $PSQL -c "SELECT pg_advisory_lock(777)" -c "SELECT pg_sleep(2.5)" >/dev/null 2>&1 &
    sleep 0.6                                           # gun-holder owns the lock now
    for i in $(seq 1 "$n"); do
        $PSQL -c "SELECT pg_advisory_lock_shared(777)" -c "$stmt" >"$OUT/$i.txt" 2>&1 &
    done
    wait
}

# same idea, but every argument is a DIFFERENT statement (one session each)
fire_each() {
    OUT=$(mktemp -d); local i=0
    $PSQL -c "SELECT pg_advisory_lock(777)" -c "SELECT pg_sleep(2.5)" >/dev/null 2>&1 &
    sleep 0.6
    for stmt in "$@"; do
        i=$((i+1))
        $PSQL -c "SELECT pg_advisory_lock_shared(777)" -c "$stmt" >"$OUT/$i.txt" 2>&1 &
    done
    wait
}

# ---------------------------------------------------------------- setup
$PSQL >/dev/null <<'SQL'
INSERT INTO city (name_fa, province) VALUES ('A','A'),('B','B');
INSERT INTO station (city_id, station_type, name, code) VALUES (1,'airport','A','AAA'),(2,'airport','B','BBB');
INSERT INTO provider (name, provider_type) VALUES ('P','airline');
INSERT INTO vehicle (provider_id, vehicle_type, registration_code, capacity) VALUES (1,'airplane','V1',10);
INSERT INTO route (origin_station_id, destination_station_id) VALUES (1,2);
BEGIN;
INSERT INTO trip (trip_type, vehicle_id, route_id, departure_time, arrival_time)
  VALUES ('flight',1,1, now()+interval '3 days', now()+interval '3 days 2 hours'),
         ('flight',1,1, now()+interval '4 days', now()+interval '4 days 2 hours'),
         ('flight',1,1, now()+interval '5 days', now()+interval '5 days 2 hours');
INSERT INTO flight_trip (trip_id, flight_number) SELECT trip_id, 'F'||trip_id FROM trip;
INSERT INTO trip_seat (trip_id, seat_class_id, seat_number) SELECT t, 1, g||'A' FROM unnest(ARRAY[1,2,3]) t, generate_series(1,10) g;
INSERT INTO trip_fare SELECT t, 1, c, p FROM unnest(ARRAY[1,2,3]) t,
       (VALUES ('adult',1000000),('child',700000),('infant',100000)) f(c,p);
COMMIT;
INSERT INTO app_user (email, phone, password_hash, first_name, last_name) VALUES ('c@t.com','0900','h','C','C');
INSERT INTO passenger (owner_user_id, first_name, last_name, national_id, birth_date, gender)
  VALUES (1,'X','Y','1','1990-01-01','male');
SQL

ITEM_SEAT='[{"passenger_id":1,"seat_class_id":1,"seat_number":"1A"}]'
ITEM_AUTO='[{"passenger_id":1,"seat_class_id":1}]'

# ------------------------------------------------- Test 1: same seat, 12 buyers
echo "== Test 1: 12 sessions fight for the SAME seat (trip 1, seat 1A) =="
fire 12 "SELECT create_booking(1, 1, '$ITEM_SEAT'::jsonb)"
OK=$(grep -lE '^[0-9]+$' "$OUT"/*.txt | wc -l)
TAKEN=$(grep -l 'SEAT_TAKEN' "$OUT"/*.txt | wc -l)
check "exactly one buyer got the seat"          1 "$OK"
check "everyone else got SEAT_TAKEN"            11 "$TAKEN"
check "only one active ticket on that seat"     1 "$($PSQL -c "SELECT count(*) FROM ticket WHERE trip_id=1 AND status='reserved'")"

# ------------------------------------------------- Test 2: oversubscribed auto-assign
echo "== Test 2: 25 sessions auto-assign seats on a 10-seat flight (trip 2) =="
fire 25 "SELECT create_booking(1, 2, '$ITEM_AUTO'::jsonb)"
OK=$(grep -lE '^[0-9]+$' "$OUT"/*.txt | wc -l)
NOSEAT=$(grep -l 'NO_SEAT_AVAILABLE' "$OUT"/*.txt | wc -l)
check "exactly 10 bookings succeeded (capacity)" 10 "$OK"
check "the other 15 were told no seat is left"   15 "$NOSEAT"
check "10 tickets with 10 DISTINCT seats"        "10/10" "$($PSQL -c "SELECT count(*)||'/'||count(DISTINCT trip_seat_id) FROM ticket WHERE trip_id=2 AND status='reserved'")"
check "no seat was sold twice anywhere"          0 "$($PSQL -c "SELECT count(*) FROM (SELECT trip_seat_id FROM ticket WHERE status IN ('reserved','issued') AND trip_seat_id IS NOT NULL GROUP BY 1 HAVING count(*)>1) x")"

# ------------------------------------------------- Test 3: wallet double spend
echo "== Test 3: wallet holds money for ONE booking; two payments race =="
$PSQL -c "SELECT wallet_deposit(1, 1000000)" >/dev/null
B1=$($PSQL -c "SELECT create_booking(1, 3, '$ITEM_AUTO'::jsonb)")
B2=$($PSQL -c "SELECT create_booking(1, 3, '$ITEM_AUTO'::jsonb)")
fire_each "SELECT pay_booking(1, $B1, 1000000)" "SELECT pay_booking(1, $B2, 1000000)"
CONF=$($PSQL -c "SELECT count(*) FROM booking WHERE booking_id IN ($B1,$B2) AND status='confirmed'")
NOBAL=$(grep -l 'INSUFFICIENT_WALLET_BALANCE' "$OUT"/*.txt | wc -l)
BAL=$($PSQL -c "SELECT balance FROM wallet WHERE user_id=1")
check "exactly one payment succeeded"               1 "$CONF"
check "the other was refused for insufficient funds" 1 "$NOBAL"
check "wallet balance is exactly 0, never negative"  0 "$BAL"

echo
dropdb --if-exists $DB 2>/dev/null
if [ "$FAILS" -eq 0 ]; then echo "ALL CONCURRENCY TESTS PASSED"; else echo "$FAILS CHECK(S) FAILED"; exit 1; fi
