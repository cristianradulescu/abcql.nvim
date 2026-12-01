package dialect

import (
	"context"
	"database/sql"
	"fmt"
	"strings"
)

// SQLite is SQLite; a "database" is a schema of the open file (main or an
// attached one).
type SQLite struct{}

// QuoteIdent wraps an identifier in double quotes, doubling embedded ones.
func (SQLite) QuoteIdent(name string) string {
	return `"` + strings.ReplaceAll(name, `"`, `""`) + `"`
}

// QuoteString wraps a string in single quotes, doubling embedded ones.
func (SQLite) QuoteString(s string) string {
	return "'" + strings.ReplaceAll(s, "'", "''") + "'"
}

// IsSystemDatabase is always false: SQLite has no system schemas to list.
func (SQLite) IsSystemDatabase(string) bool { return false }

// Databases lists the file's schemas (main, attached ones; not temp).
func (d SQLite) Databases(ctx context.Context, q Querier, _ string) ([]Database, error) {
	out := []Database{}
	err := queryRows(ctx, q, "SELECT name FROM pragma_database_list WHERE name <> 'temp' ORDER BY seq", nil,
		func(rows *sql.Rows) error {
			var name string
			if err := rows.Scan(&name); err != nil {
				return err
			}
			out = append(out, Database{Name: name, Qualified: d.QuoteIdent(name)})
			return nil
		})
	return out, err
}

// userTables selects the name and type of a schema's tables and views,
// skipping SQLite's internal sqlite_* tables.
func (d SQLite) userTables(database string) string {
	return fmt.Sprintf(`SELECT name, type FROM %s.sqlite_master
  WHERE type IN ('table', 'view') AND name NOT LIKE 'sqlite\_%%' ESCAPE '\'`, d.QuoteIdent(database))
}

func (d SQLite) Tables(ctx context.Context, q Querier, database string) ([]Table, error) {
	out := []Table{}
	err := queryRows(ctx, q, d.userTables(database)+" ORDER BY name", nil, func(rows *sql.Rows) error {
		var name, typ string
		if err := rows.Scan(&name, &typ); err != nil {
			return err
		}
		out = append(out, Table{Name: name, Type: typ, Qualified: QualifiedTable(d, database, name)})
		return nil
	})
	return out, err
}

func (d SQLite) Columns(ctx context.Context, q Querier, database, table string) ([]Column, error) {
	out := []Column{}
	err := queryRows(ctx, q, "SELECT name, type FROM pragma_table_info(?, ?) ORDER BY cid",
		[]any{table, database}, func(rows *sql.Rows) error {
			var name string
			var typ sql.NullString
			if err := rows.Scan(&name, &typ); err != nil {
				return err
			}
			out = append(out, Column{Name: name, Type: typ.String, Qualified: QualifiedTable(d, table, name)})
			return nil
		})
	return out, err
}

func (d SQLite) AllColumns(ctx context.Context, q Querier, database string) (map[string][]Column, error) {
	out := map[string][]Column{}
	query := fmt.Sprintf(
		"SELECT t.name, c.name, c.type FROM (%s) t JOIN pragma_table_info(t.name, ?) c ORDER BY t.name, c.cid",
		d.userTables(database))
	err := queryRows(ctx, q, query, []any{database}, func(rows *sql.Rows) error {
		var table, name string
		var typ sql.NullString
		if err := rows.Scan(&table, &name, &typ); err != nil {
			return err
		}
		out[table] = append(out[table], Column{Name: name, Type: typ.String})
		return nil
	})
	return out, err
}

// sqliteKeys returns the primary and foreign key rows of the tables selected
// by tablesSQL (a query with a `name` column). A foreign key without an
// explicit target column references the parent's single-column primary key.
func (SQLite) sqliteKeys(ctx context.Context, q Querier, tablesSQL string, tablesArgs []any, database string) (map[string]*Constraints, error) {
	query := fmt.Sprintf(`SELECT t.name, c.name, 'PRIMARY KEY', NULL, NULL, 'PRIMARY', 0, c.pk
FROM (%[1]s) t JOIN pragma_table_info(t.name, ?) c
WHERE c.pk > 0
UNION ALL
SELECT t.name, f."from", 'FOREIGN KEY', f."table",
  COALESCE(f."to", (SELECT p.name FROM pragma_table_info(f."table", ?) p WHERE p.pk = 1)),
  t.name || '_fk' || f.id, 1 + f.id, f.seq
FROM (%[1]s) t JOIN pragma_foreign_key_list(t.name, ?) f
ORDER BY 1, 7, 8`, tablesSQL)
	args := append(append(append(append([]any{}, tablesArgs...), database, database), tablesArgs...), database)
	var keys []keyRow
	err := queryRows(ctx, q, query, args, func(rows *sql.Rows) error {
		var r keyRow
		var order, seq int64
		if err := rows.Scan(&r.table, &r.column, &r.kind, &r.refTable, &r.refColumn, &r.constraint, &order, &seq); err != nil {
			return err
		}
		keys = append(keys, r)
		return nil
	})
	if err != nil {
		return nil, err
	}
	return groupKeys(keys), nil
}

func (d SQLite) Constraints(ctx context.Context, q Querier, database, table string) (*Constraints, error) {
	by, err := d.sqliteKeys(ctx, q, "SELECT ? AS name", []any{table}, database)
	if err != nil {
		return nil, err
	}
	if c := by[table]; c != nil {
		return c, nil
	}
	return newConstraints(), nil
}

func (d SQLite) AllConstraints(ctx context.Context, q Querier, database string) (map[string]*Constraints, error) {
	return d.sqliteKeys(ctx, q, d.userTables(database), nil, database)
}

func (SQLite) Indexes(ctx context.Context, q Querier, database, table string) ([]Index, error) {
	var g indexGrouper
	err := queryRows(ctx, q, `SELECT il.name, ii.name, il."unique"
FROM pragma_index_list(?, ?) il JOIN pragma_index_info(il.name, ?) ii
ORDER BY il.name, ii.seqno`, []any{table, database, database}, func(rows *sql.Rows) error {
		var name string
		var column sql.NullString
		var unique int64
		if err := rows.Scan(&name, &column, &unique); err != nil {
			return err
		}
		col := column.String
		if !column.Valid {
			col = "<expr>" // expression index
		}
		g.add(name, col, unique == 1)
		return nil
	})
	return g.result(), err
}
