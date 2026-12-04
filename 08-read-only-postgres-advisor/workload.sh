#!/usr/bin/env bash
# Plays a few minutes of a bad day on the demo shop database:
#   1. bulk update on orders (dead tuples, autovacuum is off there)
#   2. repeated lookups by customer_id (no index, sequential scans)
#   3. one transaction left idle while holding a row lock, and a second
#      session waiting on that lock
# Runs as the superuser inside the container. The agent never gets these rights.
set -euo pipefail

cd "$(dirname "$0")"
psql_admin() { docker compose exec -T db psql -X -q -U postgres -d shop "$@"; }

echo "1/3 Bulk update: marking old orders as archived"
psql_admin -c "UPDATE orders SET status = 'archived' WHERE created_at < now() - interval '400 days';"

echo "2/3 Lookups by customer_id (pgbench, 30 seconds)"
docker compose exec -T db sh -c 'cat > /tmp/lookup.sql <<SQL
\set customer_id random(1, 100000)
SELECT count(*), sum(total_amount) FROM orders WHERE customer_id = :customer_id;
SQL
pgbench -n -U postgres -c 4 -T 30 -f /tmp/lookup.sql shop' | grep -E 'tps|latency average'

echo "3/3 Idle transaction holding a lock, plus a blocked session"
# Session A: takes a row lock and goes idle without COMMIT.
( { echo "BEGIN; UPDATE customers SET email = 'locked@example.com' WHERE customer_id = 42;"; sleep 900; } \
    | docker compose exec -T db psql -X -q -U postgres -d shop >/dev/null 2>&1 & )
sleep 2
# Session B: wants the same row and waits.
( docker compose exec -T db psql -X -q -U postgres -d shop \
    -c "UPDATE customers SET country_code = 'PL' WHERE customer_id = 42;" >/dev/null 2>&1 & )
sleep 2

echo "Done. The lock stays for 15 minutes, or until: docker compose down"
