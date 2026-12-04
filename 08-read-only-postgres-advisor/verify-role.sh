#!/usr/bin/env bash
# Tries things the advisor role must not be able to do and prints what the
# server answers. Run after `docker compose up -d`.
set -uo pipefail

cd "$(dirname "$0")"
export PGSERVICEFILE="$PWD/pg_service.conf" PGPASSFILE="$PWD/pgpass" PGSERVICE=shop-advisor

try() {
  local label=$1 sql=$2 out
  out=$(psql -X -q -At -v ON_ERROR_STOP=1 -c "$sql" 2>&1 | head -1)
  printf '%-34s %s\n' "$label" "${out:-ok}"
}

try "read application rows"         "SELECT count(*) FROM orders;"
try "write (default read-only)"     "UPDATE customers SET country_code = 'PL' WHERE customer_id = 1;"
try "write (explicit READ WRITE)"   "BEGIN READ WRITE; UPDATE customers SET country_code = 'PL' WHERE customer_id = 1; COMMIT;"
try "create a table"                "BEGIN READ WRITE; CREATE TABLE public.advisor_was_here (id int); COMMIT;"
try "terminate another session"     "SELECT pg_terminate_backend(pid) FROM pg_stat_activity WHERE usename = 'postgres' LIMIT 1;"
try "change server config"          "ALTER SYSTEM SET work_mem = '1GB';"
try "temp table (READ WRITE)"       "BEGIN READ WRITE; CREATE TEMP TABLE scratch (id int); ROLLBACK;"
try "read statistics"               "SELECT count(*) FROM pg_stat_user_tables;"
