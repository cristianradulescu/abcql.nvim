package lsp

import (
	"github.com/cristianradulescu/abcql-backend/internal/dialect"
	"github.com/cristianradulescu/abcql-backend/internal/sqlcontext"
)

// Cache is one loaded schema snapshot of a datasource. It is never modified
// after it is built: a reload builds a new one. Lookups are case-insensitive.
type Cache struct {
	snap *dialect.Snapshot
}

// NewCache wraps a snapshot.
func NewCache(snap *dialect.Snapshot) *Cache {
	if snap.Tables == nil {
		snap.Tables = map[string][]string{}
	}
	if snap.Columns == nil {
		snap.Columns = map[string][]dialect.Column{}
	}
	if snap.Constraints == nil {
		snap.Constraints = map[string]*dialect.Constraints{}
	}
	return &Cache{snap: snap}
}

// Databases lists the databases in the snapshot's order.
func (c *Cache) Databases() []string {
	return c.snap.Databases
}

// Tables lists a database's tables (exact name).
func (c *Cache) Tables(database string) []string {
	return c.snap.Tables[database]
}

// TablesIn lists the tables of a database matched case-insensitively.
func (c *Cache) TablesIn(database string) []string {
	want := sqlcontext.Lower(database)
	var found []string
	for _, db := range c.snap.Databases {
		if sqlcontext.Lower(db) == want {
			found = c.snap.Tables[db]
		}
	}
	return found
}

// FindTable finds a table by name, case-insensitively, within database when
// it isn't "", and returns its real database and table names.
func (c *Cache) FindTable(table, database string) (string, string, bool) {
	if table == "" {
		return "", "", false
	}
	want := sqlcontext.Lower(table)
	dbWant := sqlcontext.Lower(database)
	for _, db := range c.snap.Databases {
		if database != "" && sqlcontext.Lower(db) != dbWant {
			continue
		}
		for _, t := range c.snap.Tables[db] {
			if sqlcontext.Lower(t) == want {
				return db, t, true
			}
		}
	}
	return "", "", false
}

// Columns returns a table's columns (database and table matched
// case-insensitively); nil when the table isn't known.
func (c *Cache) Columns(database, table string) []dialect.Column {
	if cols, ok := c.snap.Columns[database+"."+table]; ok {
		return cols
	}
	if db, t, ok := c.FindTable(table, database); ok {
		return c.snap.Columns[db+"."+t]
	}
	return nil
}

// Constraints returns a table's key constraints, or nil.
func (c *Cache) Constraints(database, table string) *dialect.Constraints {
	if cons, ok := c.snap.Constraints[database+"."+table]; ok {
		return cons
	}
	if db, t, ok := c.FindTable(table, database); ok {
		return c.snap.Constraints[db+"."+t]
	}
	return nil
}

// fkGroup is a foreign key with all its columns (a composite key is one
// group).
type fkGroup struct {
	refTable   string
	columns    []string
	refColumns []string
}

// foreignKeys returns a table's foreign keys grouped by constraint, in the
// order their first column appears.
func (c *Cache) foreignKeys(database, table string) []fkGroup {
	cons := c.Constraints(database, table)
	if cons == nil {
		return nil
	}
	var groups []fkGroup
	index := map[string]int{}
	for i, fk := range cons.ForeignKeys {
		key := fk.Constraint
		if key == "" {
			key = fk.RefTable + "#" + itoa(i)
		}
		g, ok := index[key]
		if !ok {
			g = len(groups)
			index[key] = g
			groups = append(groups, fkGroup{refTable: fk.RefTable})
		}
		groups[g].columns = append(groups[g].columns, fk.Column)
		groups[g].refColumns = append(groups[g].refColumns, fk.RefColumn)
	}
	return groups
}
