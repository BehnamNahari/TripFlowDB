set -euo pipefail
DB="ticketing"; WITH_DATA=0
for a in "$@"; do case "$a" in --with-data) WITH_DATA=1;; *) DB="$a";; esac; done
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
export PGOPTIONS="-c client_min_messages=warning"

if psql -X -At -d postgres -c "SELECT 1 FROM pg_database WHERE datname='$DB'" | grep -q 1; then
    echo "Database '$DB' already exists. Drop it first (dropdb $DB) or choose another name."; exit 1
fi
createdb "$DB"
for f in schema logic optimize security comments; do
    printf "%-10s" "$f.sql"; psql -X -q -d "$DB" -v ON_ERROR_STOP=1 -f "$ROOT/sql/$f.sql" && echo "ok"
done
if [ "$WITH_DATA" = "1" ]; then
    echo "Generating demo data (about 20 seconds)..."
    python3 "$ROOT/scripts/generate_data.py" --dsn "dbname=$DB" --scale 1.0 --api-bookings 400
    echo "Integrity rules:"; psql -X -d "$DB" -f "$ROOT/sql/verify_data.sql" | grep -oE "^ (PASS|FAIL)" | sort | uniq -c
fi
echo
echo "Done. Connect with:  psql -d $DB"
