-- abcql: shop
--
-- Read-only queries against the generated `shop` database (`make test-db-up`): 50k customers,
-- 200k orders, ~600k order lines and a 1M-row ledger, for long results and auto-LIMIT.

SHOW DATABASES;

SHOW TABLES;

DESCRIBE customers;
SHOW CREATE TABLE order_items;

-- No LIMIT: auto-LIMIT adds one (see the footer), the buffer keeps the query as written
SELECT * FROM customers;

SELECT * FROM products LIMIT 100;

SELECT * FROM categories;

-- A LIMIT of your own is never lowered: 5000 rows
SELECT * FROM orders LIMIT 5000;

-- `gf` on customer_id or product_id follows the foreign key; `K` on it previews the row
SELECT * FROM order_items LIMIT 100;

SELECT
  o.id,
  o.ordered_at,
  o.status,
  c.first_name,
  c.last_name,
  c.city,
  o.total
FROM orders o
JOIN customers c ON c.id = o.customer_id
ORDER BY o.ordered_at DESC
LIMIT 50;

-- Best sellers
SELECT
  p.sku,
  p.name,
  k.name AS category,
  SUM(i.quantity) AS units,
  SUM(i.quantity * i.unit_price - i.discount) AS revenue
FROM order_items i
JOIN products p ON p.id = i.product_id
JOIN categories k ON k.id = p.category_id
GROUP BY p.id, p.sku, p.name, k.name
ORDER BY revenue DESC
LIMIT 20;

-- MySQL types in the results: ENUM, DECIMAL, JSON, BIT, VARBINARY (hex), NULLs
SELECT id, email, tier, marketing_opt_in, api_token, last_login_at, notes FROM customers LIMIT 50;
SELECT id, sku, price, is_active, flags, attributes FROM products LIMIT 50;

-- An account's statement: each entry carries the balance after it
SELECT id, entry_type, amount, balance_after, counterparty_account_id, reference, created_at
FROM ledger_entries
WHERE account_id = 42
ORDER BY created_at;

-- Takes 20 seconds: press <C-c> in the results window (or :AbcqlQueryCancel) to cancel it
SELECT SLEEP(20) AS slept;
