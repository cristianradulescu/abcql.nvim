// Package dialect holds what abcql-backend knows about each database engine
// beyond opening a connection: identifier and string quoting, which databases
// are system ones, and schema introspection (databases, tables, columns,
// constraints, indexes) returned as typed values.
//
// Introspection binds names as query parameters, so no value is ever spliced
// into SQL text; only a schema qualifier (SQLite) is quoted with QuoteIdent.
package dialect

import (
	"context"
	"database/sql"
	"fmt"
)

// Querier is the part of *sql.DB and *sql.Conn introspection needs.
type Querier interface {
	QueryContext(ctx context.Context, query string, args ...any) (*sql.Rows, error)
}

// Database is a database (MySQL) or schema (SQLite: main, attached ones).
type Database struct {
	Name      string `json:"name"`
	System    bool   `json:"system"`
	Qualified string `json:"qualified"`
}

// Table is a table or view.
type Table struct {
	Name      string `json:"name"`
	Type      string `json:"type"` // "table" or "view"
	Qualified string `json:"qualified"`
}

// Column is a table column. Qualified (`table`.`column`) is set by Columns
// only, not in the batched AllColumns.
type Column struct {
	Name      string `json:"name"`
	Type      string `json:"type"`
	Qualified string `json:"qualified,omitempty"`
}

// ForeignKey is one column of a foreign key; Constraint groups the columns of
// a composite key.
type ForeignKey struct {
	Column     string `json:"column"`
	RefTable   string `json:"ref_table"`
	RefColumn  string `json:"ref_column"`
	Constraint string `json:"constraint"`
}

// Constraints are a table's primary key columns and foreign keys.
type Constraints struct {
	PrimaryKey  []string     `json:"primary_key"`
	ForeignKeys []ForeignKey `json:"foreign_keys"`
}

func newConstraints() *Constraints {
	return &Constraints{PrimaryKey: []string{}, ForeignKeys: []ForeignKey{}}
}

// Index is an index with its columns in order.
type Index struct {
	Name    string   `json:"name"`
	Columns []string `json:"columns"`
	Unique  bool     `json:"unique"`
}

// Dialect is one engine's quoting and introspection.
type Dialect interface {
	// QuoteIdent quotes an identifier (table, column, database name).
	QuoteIdent(name string) string
	// QuoteString quotes a string literal.
	QuoteString(s string) string
	// IsSystemDatabase reports whether a database ships with the server.
	IsSystemDatabase(name string) bool

	// Databases lists the databases to show for a connection to current.
	Databases(ctx context.Context, q Querier, current string) ([]Database, error)
	Tables(ctx context.Context, q Querier, database string) ([]Table, error)
	Columns(ctx context.Context, q Querier, database, table string) ([]Column, error)
	// AllColumns returns the columns of every table of a database, by table.
	AllColumns(ctx context.Context, q Querier, database string) (map[string][]Column, error)
	Constraints(ctx context.Context, q Querier, database, table string) (*Constraints, error)
	// AllConstraints returns, for every table with a key constraint, its
	// primary key and foreign keys.
	AllConstraints(ctx context.Context, q Querier, database string) (map[string]*Constraints, error)
	Indexes(ctx context.Context, q Querier, database, table string) ([]Index, error)
}

// For returns the dialect of an engine ("" means MySQL, as for exec).
func For(engine string) (Dialect, error) {
	switch engine {
	case "", "mysql":
		return MySQL{}, nil
	case "sqlite":
		return SQLite{}, nil
	}
	return nil, fmt.Errorf("unsupported engine %q", engine)
}

// QualifiedTable is the quoted database.table name.
func QualifiedTable(d Dialect, database, table string) string {
	return d.QuoteIdent(database) + "." + d.QuoteIdent(table)
}

// queryRows runs a query and calls scan for each row.
func queryRows(ctx context.Context, q Querier, query string, args []any, scan func(*sql.Rows) error) error {
	rows, err := q.QueryContext(ctx, query, args...)
	if err != nil {
		return err
	}
	defer rows.Close()
	for rows.Next() {
		if err := scan(rows); err != nil {
			return err
		}
	}
	return rows.Err()
}

// groupIndexes folds (index, column, unique) rows, ordered by index then
// column position, into indexes in first-seen order.
type indexGrouper struct {
	indexes []Index
	pos     map[string]int
}

func (g *indexGrouper) add(name, column string, unique bool) {
	if g.pos == nil {
		g.pos = map[string]int{}
		g.indexes = []Index{}
	}
	i, ok := g.pos[name]
	if !ok {
		i = len(g.indexes)
		g.pos[name] = i
		g.indexes = append(g.indexes, Index{Name: name, Columns: []string{}, Unique: unique})
	}
	g.indexes[i].Columns = append(g.indexes[i].Columns, column)
}

func (g *indexGrouper) result() []Index {
	if g.indexes == nil {
		return []Index{}
	}
	return g.indexes
}

// keyRow is one key column: a primary key column, or a foreign key column
// with its reference (refTable/refColumn invalid when unknown).
type keyRow struct {
	table, column, kind string
	refTable, refColumn sql.NullString
	constraint          string
}

// groupKeys folds key rows into constraints by table. Every table with a row
// gets an entry; a foreign key without a known reference is skipped.
func groupKeys(rows []keyRow) map[string]*Constraints {
	out := map[string]*Constraints{}
	for _, r := range rows {
		c := out[r.table]
		if c == nil {
			c = newConstraints()
			out[r.table] = c
		}
		switch {
		case r.kind == "PRIMARY KEY":
			c.PrimaryKey = append(c.PrimaryKey, r.column)
		case r.kind == "FOREIGN KEY" && r.refTable.Valid && r.refColumn.Valid:
			c.ForeignKeys = append(c.ForeignKeys, ForeignKey{
				Column: r.column, RefTable: r.refTable.String, RefColumn: r.refColumn.String, Constraint: r.constraint,
			})
		}
	}
	return out
}
