-- abcql: showcase
--
-- The SQLite showcase database (examples/showcase.db, no server needed). Open the tree to scroll
-- through its 150 tables and 4 views; the queries below exercise the results panel. The
-- datasource is read-only, so writes are refused. Regenerate the file with `make example-db`.

-- 30 columns of every shape: horizontal scrolling, `<Tab>`/`<S-Tab>` between cells, `K` on a cell
SELECT * FROM wide_everything;

-- SQL NULL, the text 'NULL', an empty string and the text 'null', in turn: only the first is NULL
SELECT id, nullable_text, always_null, email FROM wide_everything LIMIT 10;

-- Text wider than ui.cell_max_width (truncated; `K` shows all of it), embedded newlines and tabs,
-- leading/trailing spaces, wide characters
SELECT id, notes, multiline, padded, city, emoji FROM wide_everything WHERE length(notes) > 120;

-- BLOBs are shown as hex
SELECT id, avatar, typeof(avatar) FROM wide_everything LIMIT 20;

-- Columns whose names need quoting
SELECT id, "Display Name", "order", "MixedCase", a_rather_long_column_name_to_check_header_widths
FROM wide_everything
ORDER BY "order";

-- `gf` on owner_id follows the foreign key to sys_users
SELECT id, first_name, last_name, owner_id FROM wide_everything LIMIT 20;

-- A view
SELECT * FROM v_sys_user_tickets;

-- The tables and views by module
SELECT substr(name, 1, instr(name, '_') - 1) AS module, type, COUNT(*) AS relations
FROM sqlite_master
WHERE type IN ('table', 'view')
GROUP BY module, type
ORDER BY module, type;

-- Foreign keys of one table
SELECT * FROM pragma_foreign_key_list('proj_task_comments');

-- Refused: the datasource is readonly
DELETE FROM wide_everything WHERE id = 1;
