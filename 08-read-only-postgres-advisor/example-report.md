# Example report

Unedited output of one headless Claude Code run (`claude -p`) with the pg-performance-advisor skill against this demo, on PostgreSQL 18.6, 2026-10-26. Numbers will differ on your machine.

PostgreSQL Diagnostic Report - 2026-10-26

**Context:** I checked the `shop` database (PostgreSQL 18.6, primary, local Docker demo) between 11:39 and 11:41 UTC as role `advisor`. The role is not superuser, has no CREATEROLE, CREATEDB, REPLICATION or BYPASSRLS, is a member of pg_monitor, and has no SELECT or DML on any application table. Only read-only statistics and metadata queries were run, with `statement_timeout=15s` and `lock_timeout=2s`. The server started at 11:37:30, database stats have never been reset, and pg_stat_statements was reset at 11:37:12. So every counter below covers about 4 minutes of synthetic load.

**Critical**

- **A writer on `customers` has been blocked for about 3 minutes by an idle transaction, and nothing will clear it.**
  - Evidence: pid 3654 is waiting for a ShareLock on transaction 824. Transaction 824 belongs to pid 3647, which has been "idle in transaction" (ClientRead) since 11:38:13. pid 3647 holds a row lock on `customers` and `customers_pkey`. I checked twice, about 90 s apart, and the wait was still there both times. `idle_in_transaction_session_timeout=0`, `transaction_timeout=0` and `log_lock_waits=off`, so nothing will end or log this wait.
  - Impact:
    - Every writer that touches that `customers` row queues up behind it.
    - Because pid 3647 holds an open transaction ID (824), it also stops vacuum from removing dead rows anywhere in the database.
  - DBA action: the application owner commits or rolls back pid 3647. Run `pg_terminate_backend(3647)` only with explicit authorization.
  - Risk: terminating discards that session's uncommitted write to `customers`. It cannot be undone, so confirm whether the write is wanted first.
  - Separate config option: set `idle_in_transaction_session_timeout` (for example 5min) and `log_lock_waits=on` with `ALTER SYSTEM` plus a reload.
    - Risk: the timeout ends legitimate long-idle sessions.
    - Locking: none.
    - Rollback: `ALTER SYSTEM RESET` plus reload.
  - Evidence needed first: what the session belongs to (that means inspecting application name or client address, which I did not do), and whether its write should be kept.

- **`orders` is 41.6% dead rows and has never been vacuumed, because autovacuum is turned off for that table.**
  - Evidence:
    - reloptions are `{autovacuum_enabled=false}`.
    - There are 1,424,001 dead rows against 2,000,000 live ones.
    - `last_vacuum` and `last_autovacuum` are both NULL.
    - At default settings, autovacuum would have started at about 400k dead rows.
    - That reloption also turns off autoanalyze, so 1,424,001 rows (71%) changed since the last ANALYZE at 11:37:28, before the bulk update. The planner's statistics are stale.
  - Impact:
    - The dead rows are not cleaned up and the space is not reused.
    - The planner estimates `orders` from outdated statistics.
    - Indexes keep growing: all 1,424,001 updates were non-HOT, so each one added an entry to all three indexes. `orders_pkey` at 73 MB for 2M rows is consistent with that.
  - DBA action, in this order:
    1. Find out why autovacuum was disabled.
    2. `ANALYZE public.orders`.
    3. `ALTER TABLE public.orders RESET (autovacuum_enabled)`.
    4. A manual `VACUUM public.orders`.
  - Locking:
    - ANALYZE and VACUUM take ShareUpdateExclusiveLock, so reads and writes continue.
    - The ALTER TABLE takes a brief ShareUpdateExclusiveLock.
  - Risk: VACUUM causes I/O on a 227 MB heap. Note that until pid 3647 ends, VACUUM cannot remove rows newer than its transaction.
  - Rollback: `ALTER TABLE ... SET (autovacuum_enabled=false)`. ANALYZE and VACUUM need no rollback.
  - Evidence needed first: the reason autovacuum was disabled, plus `n_dead_tup` after VACUUM.
  - Note: plain VACUUM will **not** shrink the 29,108-block heap. Shrinking it takes VACUUM FULL (AccessExclusiveLock, blocks all access) or pg_repack. Treat that as a separate decision, made after the next finding is resolved.

**Warnings**

- **One statement takes 84.5% of all execution time and reads the whole `orders` table on every call.**
  - Evidence:
    - Fingerprint -1495709176356395320 ran 1,968 times at a mean of 60.75 ms, returning 1 row per call.
    - It reads about 29,067 blocks per call, which is the entire `orders` heap (29,108 blocks).
    - It spent 45 s on reads, with a 58% cache hit rate.
    - At table level, `orders` shows 5,508 sequential scans, 3.9 billion rows read, and `idx_scan=0` on all three of its indexes.
    - `shared_buffers` is 128 MB, smaller than the 227 MB heap, so the heap cache hit rate is 65% and the database-wide rate is 77.65%.
  - Validation needed before remediation:
    - I can't name an index without the statement's WHERE clause, which means authorizing query-text access or having a DBA run a plain (non-ANALYZE) EXPLAIN.
    - Run ANALYZE first.
    - Any new index should be built with `CREATE INDEX CONCURRENTLY`. It avoids blocking writes but can leave an invalid index if it fails, so check `indisvalid`. Rollback is `DROP INDEX CONCURRENTLY`.

- **The `orders.customer_id` foreign key has no index on the `orders` side.**
  - Evidence: `orders_customer_id_fkey` exists, but no `orders` index starts with `customer_id`. The 2M scans of `customers_pkey` are the foreign-key checks from inserts into `orders`.
  - Risk: deleting a customer, or changing its key, makes PostgreSQL scan all of `orders`.
  - Validation needed: whether the app deletes customers or changes their keys, and whether it queries `orders` by `customer_id`.

- **`event_log` has no primary key and no indexes.**
  - Evidence: 23 MB, 300k rows, replica identity is default, and it has never been scanned in this window.
  - Risk: if it is ever logically replicated, UPDATE and DELETE will fail. It is fine if the table is append-only and never read by key.
  - Validation needed: how the application uses the table, and whether it is replicated.

- **A small temp-file spill.**
  - Evidence: `work_mem` is 4 MB, and there were 2 temp files (31 MB) in this window. They came mainly from a single statement that wrote 2M rows (3,418 temp blocks).
  - Validation needed: only matters if large sorts or hashes recur in the real workload.

**Healthy Signals**

- XID age: 81 for the database and 63 to 69 per table. That is 0% of `autovacuum_freeze_max_age`.
- Deadlocks 0, conflicts 0, rollback rate 0.01%.
- Connections: 2 application sessions plus this check's own session. 3 of 100 used.
- No vacuum or index build running, no replicas or replication slots, no prepared transactions.
- `customers` and `event_log` cache hit rates are 98 to 99.95%. `orders` index cache hit rate is 99.96%.
- The advisor role is read-only as described.

**Limits**

- The window is about 4 minutes of synthetic workload. `idx_scan=0` on `orders_created_at_idx` (77 MB) and `orders_status_idx` (21 MB) is not evidence to drop them, and `orders_pkey` backs the primary key.
- I did not inspect query text, roles, client addresses or application names, so neither session's owner is identified.
- `pgstattuple` is installed, but I did not run it. Your scope was statistics only, and the skill requires DBA approval of each target. The next step would be `pgstattuple_approx('public.orders')` and `pgstatindex` on its three indexes.
- `pg_stats` returned nothing, because the role has no column SELECT, so I could not check for partial-index candidates.
- `statement_timeout` and `lock_timeout` are this session's own limits, not the server's configuration. No diagnostic timed out.
- One fix to the role setup: psql was blocked from running several `-c` queries in one call, so I ran each query as a separate call.
