-- The role the agent connects as.
-- pg_monitor gives read access to statistics views (pg_stat_activity,
-- pg_stat_statements, pgstattuple) without any SELECT on application tables.
-- Every transaction is read-only and short, enforced by the server, not by the agent.
CREATE ROLE advisor LOGIN PASSWORD 'demo-only-advisor' IN ROLE pg_monitor;

ALTER ROLE advisor SET default_transaction_read_only = on;
ALTER ROLE advisor SET statement_timeout = '15s';
ALTER ROLE advisor SET lock_timeout = '2s';
