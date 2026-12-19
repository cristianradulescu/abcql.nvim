-- abcql: shop
--
-- Examples for persistent sessions. The `shop` datasource has `session = "persistent"`: this
-- buffer keeps one connection, opened on its first run, so a transaction, `SET @var`, `USE`,
-- `autocommit` and temporary tables carry over from one run to the next. Each SQL buffer has its
-- own session. The docker user has the PROCESS privilege a persistent session needs.
--
-- How to use: run the statements ONE AT A TIME, top to bottom within a block (cursor on the
-- statement, `<leader>Se`), and watch the right of the editor winbar: `session #<id>`, then
-- `● TX open · N rows modified, N locked` while a transaction is open. Writes ask for
-- confirmation (`<CR>` runs, `q` cancels).
--
-- Nothing is ever committed for you: `:AbcqlTransactionCommit` / `:AbcqlTransactionRollback`
-- (or COMMIT / ROLLBACK) end a transaction, and closing the session with one open asks
-- Commit / Rollback, Rollback being the default. The blocks below roll back, except the audit_log
-- one. Rebuild the database at any time with `make test-db-reset`.

-- ---------------------------------------------------------------------------------------------
-- The session outlives a run
-- ---------------------------------------------------------------------------------------------

SELECT CONNECTION_ID() AS connection_id, DATABASE() AS db, @@autocommit AS autocommit;

SET @account := 42;

-- A separate run still sees the variable
SELECT id, number, balance, status FROM accounts WHERE id = @account;

-- ---------------------------------------------------------------------------------------------
-- A transfer, rolled back
-- ---------------------------------------------------------------------------------------------

START TRANSACTION;

-- Locks both rows: the winbar counts them as locked
SELECT id, number, balance FROM accounts WHERE id IN (42, 43) FOR UPDATE;

UPDATE accounts SET balance = balance - 25.00 WHERE id = 42;

UPDATE accounts SET balance = balance + 25.00 WHERE id = 43;

INSERT INTO ledger_entries (account_id, entry_type, amount, balance_after, counterparty_account_id, reference, created_at)
SELECT id, 'transfer_out', -25.00, balance, 43, 'TRF-DEMO', NOW(6) FROM accounts WHERE id = 42;

INSERT INTO ledger_entries (account_id, entry_type, amount, balance_after, counterparty_account_id, reference, created_at)
SELECT id, 'transfer_in', 25.00, balance, 42, 'TRF-DEMO', NOW(6) FROM accounts WHERE id = 43;

-- The new balances and entries, visible only to this session until a COMMIT
SELECT id, balance FROM accounts WHERE id IN (42, 43);
SELECT * FROM ledger_entries WHERE reference = 'TRF-DEMO';

-- Undo all of it (or :AbcqlTransactionRollback), then check again
ROLLBACK;

SELECT id, balance FROM accounts WHERE id IN (42, 43);

-- ---------------------------------------------------------------------------------------------
-- A commit (to the scratch audit_log table)
-- ---------------------------------------------------------------------------------------------

START TRANSACTION;

INSERT INTO audit_log (actor, action, detail) VALUES (CURRENT_USER(), 'demo', JSON_OBJECT('step', 1));

-- Or :AbcqlTransactionCommit
COMMIT;

SELECT * FROM audit_log ORDER BY id DESC LIMIT 10;

-- ---------------------------------------------------------------------------------------------
-- Another buffer is another session
-- ---------------------------------------------------------------------------------------------

START TRANSACTION;

UPDATE accounts SET status = 'frozen' WHERE id = 7;

-- Now open a second SQL buffer (`:vnew | setfiletype sql`, it attaches to `shop` and gets its
-- own session) and run these there, one at a time:
--
--   SELECT status FROM accounts WHERE id = 7;            -- the committed status, not 'frozen'
--   SET innodb_lock_wait_timeout = 5;
--   UPDATE accounts SET status = 'closed' WHERE id = 7;  -- waits for this buffer's lock, then
--                                                        -- fails after 5 seconds
--
-- Then back here:
ROLLBACK;

-- ---------------------------------------------------------------------------------------------
-- Statements that commit implicitly are confirmed
-- ---------------------------------------------------------------------------------------------

START TRANSACTION;

INSERT INTO audit_log (actor, action) VALUES (CURRENT_USER(), 'before DDL');

-- MySQL commits the open transaction before DDL, so the float says so: press `q` to keep the
-- transaction open (accepting commits the INSERT above)
CREATE TABLE abcql_tx_demo (id INT PRIMARY KEY);

-- A temporary table doesn't commit: no warning
CREATE TEMPORARY TABLE abcql_tx_scratch (id INT);

ROLLBACK;

DROP TABLE IF EXISTS abcql_tx_demo;

-- ---------------------------------------------------------------------------------------------
-- autocommit off
-- ---------------------------------------------------------------------------------------------

-- The winbar shows `autocommit off`: every write now opens a transaction
SET autocommit = 0;

UPDATE accounts SET balance = balance + 1 WHERE id = 42;

ROLLBACK;

SET autocommit = 1;

-- ---------------------------------------------------------------------------------------------
-- Cancel keeps the transaction
-- ---------------------------------------------------------------------------------------------

START TRANSACTION;

UPDATE accounts SET balance = balance + 1 WHERE id = 42;

-- Press <C-c> in the results window during the sleep: only the SLEEP is killed (KILL QUERY), the
-- error says the transaction is still open, and the winbar still shows it
DO SLEEP(30);

ROLLBACK;

-- ---------------------------------------------------------------------------------------------
-- The foreign-key preview sees uncommitted rows
-- ---------------------------------------------------------------------------------------------

START TRANSACTION;

UPDATE customers SET first_name = 'Uncommitted' WHERE id = (SELECT customer_id FROM orders WHERE id = 1);

-- `K` on the customer_id cell previews the customer through this session: first_name is
-- 'Uncommitted'. Another buffer's preview would show the committed name.
SELECT id, customer_id, status, total FROM orders WHERE id = 1;

ROLLBACK;

-- ---------------------------------------------------------------------------------------------
-- USE
-- ---------------------------------------------------------------------------------------------

-- The winbar shows the database while it isn't the datasource's, and the tree marks it
USE information_schema;

SELECT DATABASE() AS current_db;

USE shop;

-- ---------------------------------------------------------------------------------------------
-- Ending the session
-- ---------------------------------------------------------------------------------------------

START TRANSACTION;

UPDATE accounts SET balance = balance + 1 WHERE id = 42;

-- :AbcqlSessionClose now asks Commit / Rollback / Cancel (Rollback by default); so do deleting
-- this buffer and quitting Neovim (without Cancel). The next run opens a fresh session.
SELECT CONNECTION_ID() AS connection_id;
