package dialect

import (
	"context"
	"database/sql"
	"strings"
)

// MySQL is MySQL and MariaDB.
type MySQL struct{}

// mysqlSystemDatabases ship with every MySQL/MariaDB server (lowercase).
var mysqlSystemDatabases = map[string]bool{
	"information_schema": true, "performance_schema": true, "mysql": true, "sys": true,
}

// QuoteIdent wraps an identifier in backticks, doubling embedded ones.
func (MySQL) QuoteIdent(name string) string {
	return "`" + strings.ReplaceAll(name, "`", "``") + "`"
}

// QuoteString wraps a string in single quotes, doubling embedded ones and
// backslashes: MySQL reads a backslash in a string as an escape, so `'`
// would otherwise end the literal early. (Under NO_BACKSLASH_ESCAPES a
// doubled backslash reads as two, which changes the value but can't end the
// literal.)
func (MySQL) QuoteString(s string) string {
	return "'" + strings.NewReplacer(`\`, `\\`, "'", "''").Replace(s) + "'"
}

// IsSystemDatabase reports information_schema, performance_schema, mysql and sys.
func (MySQL) IsSystemDatabase(name string) bool {
	return mysqlSystemDatabases[strings.ToLower(name)]
}

// Databases lists the connection's database plus the system schemas, in the
// server's order (other databases have datasources of their own).
func (d MySQL) Databases(ctx context.Context, q Querier, current string) ([]Database, error) {
	out := []Database{}
	err := queryRows(ctx, q, "SHOW DATABASES", nil, func(rows *sql.Rows) error {
		var name string
		if err := rows.Scan(&name); err != nil {
			return err
		}
		system := d.IsSystemDatabase(name)
		if name == current || system {
			out = append(out, Database{Name: name, System: system, Qualified: d.QuoteIdent(name)})
		}
		return nil
	})
	return out, err
}

func (d MySQL) Tables(ctx context.Context, q Querier, database string) ([]Table, error) {
	out := []Table{}
	err := queryRows(ctx, q,
		"SELECT TABLE_NAME, TABLE_TYPE FROM INFORMATION_SCHEMA.TABLES WHERE TABLE_SCHEMA = ? ORDER BY TABLE_NAME",
		[]any{database}, func(rows *sql.Rows) error {
			var name string
			var kind sql.NullString
			if err := rows.Scan(&name, &kind); err != nil {
				return err
			}
			typ := "table"
			if strings.Contains(strings.ToUpper(kind.String), "VIEW") {
				typ = "view"
			}
			out = append(out, Table{Name: name, Type: typ, Qualified: QualifiedTable(d, database, name)})
			return nil
		})
	return out, err
}

func (d MySQL) Columns(ctx context.Context, q Querier, database, table string) ([]Column, error) {
	out := []Column{}
	err := queryRows(ctx, q,
		"SELECT COLUMN_NAME, COLUMN_TYPE FROM INFORMATION_SCHEMA.COLUMNS WHERE TABLE_SCHEMA = ? AND TABLE_NAME = ? ORDER BY ORDINAL_POSITION",
		[]any{database, table}, func(rows *sql.Rows) error {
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

func (MySQL) AllColumns(ctx context.Context, q Querier, database string) (map[string][]Column, error) {
	out := map[string][]Column{}
	err := queryRows(ctx, q,
		"SELECT TABLE_NAME, COLUMN_NAME, COLUMN_TYPE FROM INFORMATION_SCHEMA.COLUMNS WHERE TABLE_SCHEMA = ? ORDER BY TABLE_NAME, ORDINAL_POSITION",
		[]any{database}, func(rows *sql.Rows) error {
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

// mysqlKeysSQL selects primary and foreign key columns; %s is an extra
// condition and the ORDER BY.
const mysqlKeysSQL = `SELECT kcu.TABLE_NAME, kcu.COLUMN_NAME, tc.CONSTRAINT_TYPE,
  kcu.REFERENCED_TABLE_NAME, kcu.REFERENCED_COLUMN_NAME, kcu.CONSTRAINT_NAME
FROM INFORMATION_SCHEMA.KEY_COLUMN_USAGE kcu
JOIN INFORMATION_SCHEMA.TABLE_CONSTRAINTS tc
  ON kcu.CONSTRAINT_NAME = tc.CONSTRAINT_NAME
  AND kcu.TABLE_SCHEMA = tc.TABLE_SCHEMA
  AND kcu.TABLE_NAME = tc.TABLE_NAME
WHERE kcu.TABLE_SCHEMA = ?`

func mysqlKeys(ctx context.Context, q Querier, query string, args []any) (map[string]*Constraints, error) {
	var keys []keyRow
	err := queryRows(ctx, q, query, args, func(rows *sql.Rows) error {
		var r keyRow
		if err := rows.Scan(&r.table, &r.column, &r.kind, &r.refTable, &r.refColumn, &r.constraint); err != nil {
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

func (MySQL) Constraints(ctx context.Context, q Querier, database, table string) (*Constraints, error) {
	by, err := mysqlKeys(ctx, q,
		mysqlKeysSQL+" AND kcu.TABLE_NAME = ?\nORDER BY tc.CONSTRAINT_TYPE, kcu.ORDINAL_POSITION",
		[]any{database, table})
	if err != nil {
		return nil, err
	}
	if c := by[table]; c != nil {
		return c, nil
	}
	return newConstraints(), nil
}

func (MySQL) AllConstraints(ctx context.Context, q Querier, database string) (map[string]*Constraints, error) {
	return mysqlKeys(ctx, q,
		mysqlKeysSQL+"\nORDER BY kcu.TABLE_NAME, tc.CONSTRAINT_TYPE, kcu.CONSTRAINT_NAME, kcu.ORDINAL_POSITION",
		[]any{database})
}

func (MySQL) Indexes(ctx context.Context, q Querier, database, table string) ([]Index, error) {
	var g indexGrouper
	err := queryRows(ctx, q,
		`SELECT INDEX_NAME, COLUMN_NAME, NON_UNIQUE FROM INFORMATION_SCHEMA.STATISTICS
WHERE TABLE_SCHEMA = ? AND TABLE_NAME = ? ORDER BY INDEX_NAME, SEQ_IN_INDEX`,
		[]any{database, table}, func(rows *sql.Rows) error {
			var name string
			var column sql.NullString
			var nonUnique int64
			if err := rows.Scan(&name, &column, &nonUnique); err != nil {
				return err
			}
			col := column.String
			if !column.Valid {
				col = "<expr>" // MySQL 8 functional key part
			}
			g.add(name, col, nonUnique == 0)
			return nil
		})
	return g.result(), err
}
