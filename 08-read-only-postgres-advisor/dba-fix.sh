#!/usr/bin/env bash
# The human step: what a DBA runs after reading the agent's report.
# Runs as the superuser inside the container. The agent never runs this.
set -euo pipefail

cd "$(dirname "$0")"
psql_admin() { docker compose exec -T db psql -X -U postgres -d shop "$@"; }

echo "1/4 End the idle transaction that blocks writers"
psql_admin -At -c "SELECT pid, pg_terminate_backend(pid) FROM pg_stat_activity
                   WHERE datname = 'shop' AND state = 'idle in transaction';"

echo "2/4 Re-enable autovacuum on orders, refresh statistics, vacuum"
psql_admin -q -c "ALTER TABLE orders RESET (autovacuum_enabled);"
psql_admin -q -c "VACUUM (ANALYZE) orders;"
psql_admin -c "SELECT n_live_tup, n_dead_tup FROM pg_stat_user_tables WHERE relname = 'orders';"

echo "3/4 Index for lookups by customer_id (does not block writes)"
psql_admin -q -c "CREATE INDEX CONCURRENTLY orders_customer_id_idx ON orders (customer_id);"
psql_admin -c "EXPLAIN SELECT count(*), sum(total_amount) FROM orders WHERE customer_id = 42;"

echo "4/4 Same lookup workload as before (pgbench, 30 seconds)"
docker compose exec -T db sh -c 'pgbench -n -U postgres -c 4 -T 30 -f /tmp/lookup.sql shop' \
  | grep -E 'tps|latency average'
