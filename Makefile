# Convenience targets (Linux/macOS/WSL).  Override the database with:  make setup DB=mydb
DB ?= ticketing

.PHONY: setup data verify test demo docs rebuild benchmark clean
setup:      ## create the database and load schema, logic, optimisations, security, comments
	bash scripts/setup.sh $(DB)
data:       ## create the database AND load about 20k users / 67k bookings of demo data
	bash scripts/setup.sh $(DB) --with-data
verify:     ## 29 data-integrity rules
	psql -d $(DB) -f sql/verify_data.sql
test:       ## business-rule tests, security tests, concurrency tests, backup drill
	psql -d $(DB) -f sql/test_logic.sql
	python3 scripts/test_security.py --db $(DB)
	bash scripts/concurrency_test.sh
	bash scripts/backup_restore_test.sh $(DB)
demo:       ## guided walk through every role
	psql -d $(DB) -f sql/demo_walkthrough.sql
docs:       ## regenerate ERD images and the data dictionary from the live database
	python3 scripts/make_docs.py --dsn "dbname=$(DB)"
rebuild:    ## rebuild everything from zero in a throw-away database and run every test
	bash scripts/rebuild_all.sh
benchmark:  ## time the 28 queries and run the before/after index experiments
	python3 scripts/benchmark.py --dsn "dbname=$(DB)" scan
	python3 scripts/benchmark.py --dsn "dbname=$(DB)" experiments
clean:
	dropdb --if-exists $(DB)
