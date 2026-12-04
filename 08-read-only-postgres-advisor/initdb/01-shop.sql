-- A small shop with a few classic problems planted on purpose:
--   * orders.customer_id has no index (sequential scans on every lookup)
--   * orders_status_idx is never used by the workload
--   * event_log has no primary key
--   * autovacuum is off on orders, so dead tuples pile up after updates

CREATE EXTENSION IF NOT EXISTS pg_stat_statements;
CREATE EXTENSION IF NOT EXISTS pgstattuple;

CREATE TABLE customers (
    customer_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    email text NOT NULL,
    country_code char(2) NOT NULL,
    created_at timestamptz NOT NULL
);

CREATE TABLE orders (
    order_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    customer_id bigint NOT NULL REFERENCES customers (customer_id),
    status text NOT NULL,
    total_amount numeric(10, 2) NOT NULL,
    created_at timestamptz NOT NULL
) WITH (autovacuum_enabled = false);

CREATE INDEX orders_status_idx ON orders (status);
CREATE INDEX orders_created_at_idx ON orders (created_at);

CREATE TABLE event_log (
    event_type text NOT NULL,
    payload jsonb,
    created_at timestamptz NOT NULL
);

INSERT INTO customers (email, country_code, created_at)
SELECT
    'customer' || g || '@example.com',
    (ARRAY['PL', 'DE', 'US', 'GB', 'FR'])[1 + g % 5],
    now() - make_interval(days => g % 1500)
FROM generate_series(1, 100000) AS g;

INSERT INTO orders (customer_id, status, total_amount, created_at)
SELECT
    1 + (g::bigint * 7919) % 100000,
    (ARRAY['new', 'paid', 'shipped', 'delivered'])[1 + g % 4],
    round((random() * 500)::numeric, 2),
    now() - make_interval(mins => g)
FROM generate_series(1, 2000000) AS g;

INSERT INTO event_log (event_type, payload, created_at)
SELECT
    (ARRAY['page_view', 'add_to_cart', 'checkout'])[1 + g % 3],
    jsonb_build_object('session', g % 5000),
    now() - make_interval(secs => g)
FROM generate_series(1, 300000) AS g;

ANALYZE;
