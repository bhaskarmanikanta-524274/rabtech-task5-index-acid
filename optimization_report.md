# RabTech Academy — Task 5
## Query Index Tuning, Execution Plans & ACID Transactions

### Objective

Optimize slow database queries using `EXPLAIN ANALYZE`, B-tree/composite indexes and a partial index, then demonstrate safe ACID transaction blocks for concurrent inventory updates.

### Dataset

The accompanying `transaction_scripts.sql` generates **60,000 sales-order rows** with:

- 20 tenants
- 5,000 simulated customers
- dates across two years
- four order statuses
- five regions
- realistic numeric order amounts

`ANALYZE sales_orders` is run before the execution-plan tests so PostgreSQL has current statistics.

---

## 1. Query chosen for optimization

The primary query filters by:

- `tenant_id`
- `order_status`
- `order_date`

and sorts by `order_date DESC`.

```sql
SELECT order_id, customer_id, order_date, total_amount
FROM sales_orders
WHERE tenant_id = 7
  AND order_status IN ('PAID', 'SHIPPED')
  AND order_date BETWEEN DATE '2026-01-01' AND DATE '2026-06-30'
ORDER BY order_date DESC;
```

### Before indexing

Run the first `EXPLAIN (ANALYZE, BUFFERS)` in `transaction_scripts.sql` before creating any indexes.

With 60,000 rows and no supporting composite index, PostgreSQL will generally need to inspect a large portion of `sales_orders`; depending on planner statistics and hardware, this can appear as a sequential scan followed by filtering and possibly sorting.

**Do not copy a fabricated execution time into the report.** The actual `Execution Time`, cost and chosen plan should be taken from the PostgreSQL environment where the script is executed.

---

## 2. B-tree composite index

The first optimization is:

```sql
CREATE INDEX idx_sales_orders_tenant_status_date
ON sales_orders (tenant_id, order_status, order_date);
```

### Why this index?

The query first narrows by tenant and status, then applies a date range. A composite B-tree matches this access pattern much better than three unrelated single-column indexes.

Run the second `EXPLAIN (ANALYZE, BUFFERS)` after creating the index.

A selective workload may produce an Index Scan or Bitmap Index/Heap Scan instead of scanning the complete table. The exact plan depends on PostgreSQL's cost model and data distribution.

---

## 3. Covering index

The script also creates:

```sql
CREATE INDEX idx_sales_orders_covering
ON sales_orders (tenant_id, order_status, order_date DESC)
INCLUDE (customer_id, total_amount);
```

The `INCLUDE` columns are not search keys; they provide additional values that can allow an index-only scan when PostgreSQL's visibility map permits it.

This can reduce heap access for the selected columns.

---

## 4. Partial index

For active-order analytics:

```sql
CREATE INDEX idx_sales_orders_active_tenant_date
ON sales_orders (tenant_id, order_date DESC)
WHERE order_status IN ('PLACED', 'PAID', 'SHIPPED');
```

This index is smaller than a full-table index for workloads that repeatedly ignore cancelled orders.

---

## 5. What to record from EXPLAIN ANALYZE

For the before/after comparison, record:

| Metric | Before index | After index |
|---|---|---|
| Scan type | Record actual output | Record actual output |
| Planning Time | Record actual output | Record actual output |
| Execution Time | Record actual output | Record actual output |
| Rows scanned/returned | Record actual output | Record actual output |
| Buffers | Record actual output | Record actual output |

The important evidence is the actual PostgreSQL plan. Execution time should not be guessed because it varies by machine and PostgreSQL configuration.

---

# 6. ACID transaction design

The inventory examples demonstrate all four ACID properties.

### Atomicity

An order that updates multiple inventory rows must either update all required rows or none. The multi-product transaction uses `ROLLBACK` when a required update cannot be completed.

### Consistency

`CHECK (available_qty >= 0)` prevents negative inventory. Primary and foreign keys also protect relational integrity.

### Isolation

`SELECT ... FOR UPDATE` locks the selected inventory rows until the transaction ends. Concurrent transactions attempting to modify the same product must wait, preventing lost updates.

### Durability

`COMMIT` makes the successful inventory changes durable according to PostgreSQL's transaction guarantees.

---

## 7. Deadlock prevention

For multi-product transactions, rows are locked in deterministic `product_id` order:

```sql
SELECT product_id, available_qty
FROM inventory
WHERE product_id IN (1, 2)
ORDER BY product_id
FOR UPDATE;
```

Using a consistent lock order across transactions reduces the chance of circular wait/deadlocks.

---

## 8. Deliverables

This repository contains exactly the proof requested for Task 5:

- `optimization_report.md`
- `transaction_scripts.sql`

Run the SQL in PostgreSQL and add the actual `EXPLAIN ANALYZE` output to your report if the evaluator expects execution-plan evidence.

**Important:** The data is simulated specifically for the internship exercise.
