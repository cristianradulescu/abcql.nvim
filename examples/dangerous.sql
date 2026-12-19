-- abcql: shop
--
-- Examples for the dangerous-statement lint (`query.lint_dangerous`, on by default).
--
-- Every statement in the first section gets a WARNING diagnostic on its keyword, and running it
-- always opens the confirmation float with the reason in its title, even with `confirm = "never"`.
-- The second section shows look-alikes that are NOT flagged.
--
-- These statements really modify data: press `q` in the confirmation float to cancel.
-- If you do run one, rebuild the test database: `make test-db-reset`.

-- ---------------------------------------------------------------------------------------------
-- Flagged
-- ---------------------------------------------------------------------------------------------

-- UPDATE without WHERE affects every row in customers
UPDATE customers SET tier = 'gold';

-- DELETE without WHERE affects every row in order_items
DELETE FROM order_items;

-- Modifiers and SQLite's `OR <conflict>` are skipped when naming the target table
UPDATE LOW_PRIORITY IGNORE products SET price = 0;

-- A literal always-true condition is no better than no WHERE at all
DELETE FROM ledger_entries WHERE 1;
UPDATE accounts SET status = 'frozen' WHERE 1 = 1;
DELETE FROM orders WHERE TRUE;

-- A LIMIT caps the damage, but without ORDER BY the rows it hits are arbitrary
DELETE FROM ledger_entries LIMIT 100;
-- ... and with ORDER BY it is still up to 100 rows, not a filter
DELETE FROM ledger_entries ORDER BY created_at LIMIT 100;

-- A WHERE inside a subquery does not restrict the outer statement
UPDATE customers SET city = (SELECT name FROM categories WHERE id = 1);

-- A WHERE inside a string or comment does not count either
UPDATE categories SET name = 'WHERE id = 1' /* WHERE id = 1 */;

-- A CTE's WHERE does not restrict the statement that follows it
WITH recent AS (SELECT id FROM orders WHERE ordered_at > '2025-12-01')
UPDATE orders SET status = 'paid';

-- Joins that keep every row of the target table: LEFT/RIGHT, CROSS, NATURAL, comma joins,
-- and a JOIN with no ON/USING
UPDATE customers c LEFT JOIN orders o ON o.customer_id = c.id SET c.notes = 'x';
DELETE c FROM customers c CROSS JOIN categories k;
UPDATE customers c, orders o SET o.status = 'cancelled';
DELETE o FROM orders o JOIN order_items i;

-- TRUNCATE removes every row in the table
TRUNCATE TABLE audit_log;
TRUNCATE ledger_entries;

-- Several statements on one line are linted one by one: only the DELETE is flagged
SELECT COUNT(*) FROM audit_log; DELETE FROM audit_log; SELECT COUNT(*) FROM audit_log;

-- ---------------------------------------------------------------------------------------------
-- Not flagged
-- ---------------------------------------------------------------------------------------------

-- A real WHERE (a normal write: confirmed only if your `confirm` policy says so)
UPDATE customers SET last_name = 'Smith' WHERE id = 42;
DELETE FROM ledger_entries WHERE account_id = 42 AND created_at < '2024-02-01';
DELETE FROM ledger_entries WHERE account_id = 42 LIMIT 1;

-- An inner join with ON/USING already restricts the target table
UPDATE customers c JOIN accounts a ON a.customer_id = c.id SET c.tier = 'platinum';
DELETE i FROM order_items i INNER JOIN orders o ON o.id = i.order_id;

-- DROP is not linted (it goes through the regular write confirmation)
DROP TABLE IF EXISTS scratch;

-- Reads are never flagged
SELECT * FROM customers;
