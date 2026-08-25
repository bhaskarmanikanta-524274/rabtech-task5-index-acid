-- RabTech Academy Task 5
-- Query Index Tuning, Execution Plans & ACID Transactions
-- PostgreSQL
--
-- This script creates 60,000+ simulated order rows, demonstrates
-- EXPLAIN ANALYZE before/after indexing, and provides safe ACID
-- transaction blocks for concurrent inventory updates.

-- ============================================================
-- 1. SIMULATED DATASET: 60,000+ ROWS
-- ============================================================

DROP TABLE IF EXISTS sales_orders CASCADE;
DROP TABLE IF EXISTS inventory CASCADE;

CREATE TABLE sales_orders (
    order_id BIGSERIAL PRIMARY KEY,
    tenant_id BIGINT NOT NULL,
    customer_id BIGINT NOT NULL,
    order_date DATE NOT NULL,
    order_status VARCHAR(20) NOT NULL
        CHECK (order_status IN ('PLACED','PAID','SHIPPED','CANCELLED')),
    region VARCHAR(30) NOT NULL,
    total_amount NUMERIC(12,2) NOT NULL CHECK (total_amount >= 0)
);

INSERT INTO sales_orders
    (tenant_id, customer_id, order_date, order_status, region, total_amount)
SELECT
    ((g - 1) % 20) + 1,
    ((g - 1) % 5000) + 1,
    DATE '2025-01-01' + ((g * 7) % 730),
    CASE (g % 4)
        WHEN 0 THEN 'PLACED'
        WHEN 1 THEN 'PAID'
        WHEN 2 THEN 'SHIPPED'
        ELSE 'CANCELLED'
    END,
    CASE (g % 5)
        WHEN 0 THEN 'North'
        WHEN 1 THEN 'South'
        WHEN 2 THEN 'East'
        WHEN 3 THEN 'West'
        ELSE 'Central'
    END,
    ROUND((50 + ((g * 37) % 195000))::numeric, 2)
FROM generate_series(1, 60000) AS s(g);

ANALYZE sales_orders;

-- ============================================================
-- 2. SLOW QUERY BEFORE INDEXING
-- ============================================================
-- Business question:
-- Find paid/shipped orders for one tenant in a date range.
--
-- Run EXPLAIN ANALYZE before creating the indexes.

EXPLAIN (ANALYZE, BUFFERS)
SELECT order_id, customer_id, order_date, total_amount
FROM sales_orders
WHERE tenant_id = 7
  AND order_status IN ('PAID', 'SHIPPED')
  AND order_date BETWEEN DATE '2026-01-01' AND DATE '2026-06-30'
ORDER BY order_date DESC;

-- ============================================================
-- 3. STRATEGIC B-TREE INDEX
-- ============================================================
-- Composite B-tree follows the query's equality/filter columns
-- before the date range column.

CREATE INDEX idx_sales_orders_tenant_status_date
ON sales_orders (tenant_id, order_status, order_date);

ANALYZE sales_orders;

-- ============================================================
-- 4. EXPLAIN ANALYZE AFTER B-TREE INDEX
-- ============================================================

EXPLAIN (ANALYZE, BUFFERS)
SELECT order_id, customer_id, order_date, total_amount
FROM sales_orders
WHERE tenant_id = 7
  AND order_status IN ('PAID', 'SHIPPED')
  AND order_date BETWEEN DATE '2026-01-01' AND DATE '2026-06-30'
ORDER BY order_date DESC;

-- ============================================================
-- 5. COVERING INDEX
-- ============================================================
-- INCLUDE avoids requiring the indexed query to fetch total_amount
-- from the heap when PostgreSQL can perform an index-only scan.

CREATE INDEX idx_sales_orders_covering
ON sales_orders (tenant_id, order_status, order_date DESC)
INCLUDE (customer_id, total_amount);

ANALYZE sales_orders;

EXPLAIN (ANALYZE, BUFFERS)
SELECT order_id, customer_id, order_date, total_amount
FROM sales_orders
WHERE tenant_id = 7
  AND order_status IN ('PAID', 'SHIPPED')
  AND order_date BETWEEN DATE '2026-01-01' AND DATE '2026-06-30'
ORDER BY order_date DESC;

-- ============================================================
-- 6. PARTIAL INDEX FOR ACTIVE ORDERS
-- ============================================================
-- Useful when analytical queries frequently exclude cancelled orders.

CREATE INDEX idx_sales_orders_active_tenant_date
ON sales_orders (tenant_id, order_date DESC)
WHERE order_status IN ('PLACED', 'PAID', 'SHIPPED');

EXPLAIN (ANALYZE, BUFFERS)
SELECT COUNT(*) AS active_orders,
       SUM(total_amount) AS active_value
FROM sales_orders
WHERE tenant_id = 7
  AND order_status IN ('PLACED', 'PAID', 'SHIPPED')
  AND order_date >= DATE '2026-01-01';

-- ============================================================
-- 7. TRANSACTION TABLE
-- ============================================================

CREATE TABLE inventory (
    product_id BIGINT PRIMARY KEY,
    product_name VARCHAR(120) NOT NULL,
    available_qty INTEGER NOT NULL CHECK (available_qty >= 0),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP
);

INSERT INTO inventory(product_id, product_name, available_qty)
VALUES
    (1, 'Laptop Stand', 100),
    (2, 'Wireless Mouse', 150),
    (3, 'Mechanical Keyboard', 80);

-- ============================================================
-- 8. SAFE ACID TRANSACTION: SINGLE PRODUCT
-- ============================================================
-- SELECT ... FOR UPDATE serializes concurrent updates to the same
-- inventory row and prevents lost updates.

BEGIN;

SELECT product_id, available_qty
FROM inventory
WHERE product_id = 1
FOR UPDATE;

-- Application must check that available_qty >= requested quantity
-- before executing the UPDATE. Example request: 3 units.

UPDATE inventory
SET available_qty = available_qty - 3,
    updated_at = CURRENT_TIMESTAMP
WHERE product_id = 1
  AND available_qty >= 3;

-- In application code, verify that the UPDATE affected exactly 1 row.
-- If it affected 0 rows, use ROLLBACK instead of COMMIT.

COMMIT;

-- ============================================================
-- 9. SAFE ACID TRANSACTION: MULTI-PRODUCT ORDER
-- ============================================================
-- Lock rows in deterministic product_id order to reduce deadlock risk.

BEGIN;

SELECT product_id, available_qty
FROM inventory
WHERE product_id IN (1, 2)
ORDER BY product_id
FOR UPDATE;

UPDATE inventory
SET available_qty = available_qty - 2,
    updated_at = CURRENT_TIMESTAMP
WHERE product_id = 1
  AND available_qty >= 2;

UPDATE inventory
SET available_qty = available_qty - 1,
    updated_at = CURRENT_TIMESTAMP
WHERE product_id = 2
  AND available_qty >= 1;

-- Application verifies both updates affected 1 row.
-- If either update affects 0 rows:
-- ROLLBACK;

COMMIT;

-- ============================================================
-- 10. FAILURE / ROLLBACK EXAMPLE
-- ============================================================
-- Demonstrates atomicity: an intentionally impossible quantity
-- causes the transaction to be rolled back.

BEGIN;

SELECT product_id, available_qty
FROM inventory
WHERE product_id = 3
FOR UPDATE;

UPDATE inventory
SET available_qty = available_qty - 100000,
    updated_at = CURRENT_TIMESTAMP
WHERE product_id = 3
  AND available_qty >= 100000;

-- Expected affected rows: 0.
-- Application must detect this and rollback all work in this transaction.

ROLLBACK;

-- ============================================================
-- 11. OPTIONAL CLEANUP
-- ============================================================
-- DROP INDEX idx_sales_orders_tenant_status_date;
-- DROP INDEX idx_sales_orders_covering;
-- DROP INDEX idx_sales_orders_active_tenant_date;
-- DROP TABLE sales_orders;
-- DROP TABLE inventory;
