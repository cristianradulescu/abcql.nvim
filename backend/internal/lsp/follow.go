package lsp

import (
	"fmt"
	"regexp"
	"strconv"
	"strings"

	"github.com/cristianradulescu/abcql-backend/internal/dialect"
	"github.com/cristianradulescu/abcql-backend/internal/sqlcontext"
	"github.com/cristianradulescu/abcql-backend/internal/sqltext"
)

// FollowParams are the params of abcql/follow: a result cell.
type FollowParams struct {
	// Query produced the result.
	Query string `json:"query"`
	// Database is the database the query ran in ("" when unknown).
	Database string   `json:"database"`
	Headers  []string `json:"headers"`
	// Column is the 0-based index of the cell's column in Headers.
	Column int `json:"column"`
	// Row holds the result row's cells; null is NULL, and so is the text
	// "NULL" unless TypedNulls is set.
	Row []any `json:"row"`
	// TypedNulls says only null cells are NULL (abcql.nvim sends it).
	TypedNulls bool `json:"typed_nulls"`
}

// FollowTarget is a foreign key a result column belongs to.
type FollowTarget struct {
	// Label reads `orders.customer_id → customers.id`.
	Label       string   `json:"label"`
	Database    string   `json:"database"`
	Table       string   `json:"table"`
	RefDatabase string   `json:"ref_database"`
	RefTable    string   `json:"ref_table"`
	Columns     []string `json:"columns"`
	RefColumns  []string `json:"ref_columns"`
	// ColIndices are the 0-based result columns of Columns.
	ColIndices []int `json:"col_indices"`
	// SQL selects the referenced row; Error says why there is none (a NULL key).
	SQL   string `json:"sql,omitempty"`
	Error string `json:"error,omitempty"`
}

// FollowResult answers abcql/follow. Targets is empty when the column is no
// foreign key of the query's tables, or when the schema isn't loaded
// (SchemaStatus says which).
type FollowResult struct {
	Targets      []FollowTarget `json:"targets"`
	SchemaStatus string         `json:"schema_status"`
}

// followTables are the statement's tables found in the cache, preferring the
// result's database.
func followTables(cache *Cache, database, sql string) []tableRef {
	var found []tableRef
	for _, name := range sqltext.TableNames(sql) {
		db, real, ok := "", "", false
		if database != "" {
			db, real, ok = cache.FindTable(name, database)
		}
		if !ok {
			db, real, ok = cache.FindTable(name, "")
		}
		if ok {
			found = append(found, tableRef{database: db, name: real})
		}
	}
	return found
}

// headerIndex is the index of a header (case-insensitive), preferring
// preferred when it matches; -1 when there is none.
func headerIndex(headers []string, column string, preferred int) int {
	want := sqlcontext.Lower(column)
	if preferred >= 0 && preferred < len(headers) && sqlcontext.Lower(headers[preferred]) == want {
		return preferred
	}
	for i, h := range headers {
		if sqlcontext.Lower(h) == want {
			return i
		}
	}
	return -1
}

// followTargets are the foreign keys result column col belongs to. A
// composite key qualifies only when all of its columns are in the result.
// Keys of different tables that point at the same referenced columns are
// listed once.
func followTargets(cache *Cache, database, sql string, headers []string, col int) []FollowTarget {
	targets := []FollowTarget{}
	if col < 0 || col >= len(headers) || sql == "" {
		return targets
	}
	header := sqlcontext.Lower(headers[col])
	seen := map[string]bool{}
	for _, t := range followTables(cache, database, sql) {
		for _, fk := range cache.foreignKeys(t.database, t.name) {
			hasHeader := false
			indices := []int{}
			for _, c := range fk.columns {
				hasHeader = hasHeader || sqlcontext.Lower(c) == header
				if i := headerIndex(headers, c, col); i >= 0 {
					indices = append(indices, i)
				}
			}
			refDB, refTable, ok := cache.FindTable(fk.refTable, t.database)
			if !ok {
				refDB, refTable = t.database, fk.refTable
			}
			id := sqlcontext.Lower(refDB + "." + refTable + "(" + strings.Join(fk.refColumns, ",") + ")")
			if hasHeader && len(indices) == len(fk.columns) && !seen[id] {
				seen[id] = true
				target := FollowTarget{
					Database: t.database, Table: t.name, RefDatabase: refDB, RefTable: refTable,
					Columns: fk.columns, RefColumns: fk.refColumns, ColIndices: indices,
				}
				target.Label = followLabel(&target)
				targets = append(targets, target)
			}
		}
	}
	return targets
}

// followLabel reads `orders.customer_id → customers.id`, a composite key as
// `invoices.(order_id, line) → order_items.(order_id, line)`.
func followLabel(t *FollowTarget) string {
	cols := func(list []string) string {
		if len(list) == 1 {
			return list[0]
		}
		return "(" + strings.Join(list, ", ") + ")"
	}
	return fmt.Sprintf("%s.%s → %s.%s", t.Table, cols(t.Columns), t.RefTable, cols(t.RefColumns))
}

var numericTypes = []string{"int", "dec", "numeric", "float", "double", "real"}

func isNumericType(typ string) bool {
	typ = sqlcontext.Lower(typ)
	for _, n := range numericTypes {
		if strings.Contains(typ, n) {
			return true
		}
	}
	return false
}

var numberRe = regexp.MustCompile(`^-?[0-9]+\.?[0-9]*$`)

// cellText is a cell's text and whether it is NULL: null or missing, or the
// text "NULL" unless typed.
func cellText(row []any, i int, typed bool) (string, bool) {
	if i < 0 || i >= len(row) || row[i] == nil {
		return "", true
	}
	switch v := row[i].(type) {
	case string:
		return v, !typed && v == "NULL"
	case float64:
		return strconv.FormatFloat(v, 'f', -1, 64), false
	case bool:
		return strconv.FormatBool(v), false
	}
	return fmt.Sprint(row[i]), false
}

// followSQL builds the SELECT of the row a target points at: a number in a
// numeric column is left bare, any other value quoted. A table outside the
// connection's database is qualified.
func followSQL(cache *Cache, d dialect.Dialect, current string, t *FollowTarget, row []any, typed bool) (string, error) {
	refTypes := map[string]string{}
	for _, c := range cache.Columns(t.RefDatabase, t.RefTable) {
		refTypes[sqlcontext.Lower(c.Name)] = c.Type
	}
	conds := make([]string, len(t.RefColumns))
	for i, refCol := range t.RefColumns {
		value, null := cellText(row, t.ColIndices[i], typed)
		if null {
			return "", fmt.Errorf("%s is NULL, it references nothing", t.Columns[i])
		}
		literal := d.QuoteString(value)
		if isNumericType(refTypes[sqlcontext.Lower(refCol)]) && numberRe.MatchString(value) {
			literal = value
		}
		conds[i] = d.QuoteIdent(refCol) + " = " + literal
	}
	name := d.QuoteIdent(t.RefTable)
	if current == "" || sqlcontext.Lower(current) != sqlcontext.Lower(t.RefDatabase) {
		name = dialect.QualifiedTable(d, t.RefDatabase, t.RefTable)
	}
	return fmt.Sprintf("SELECT * FROM %s WHERE %s", name, strings.Join(conds, " AND ")), nil
}

// followCell resolves the foreign keys of a result cell and their SQL.
func followCell(cache *Cache, d dialect.Dialect, current string, p FollowParams) []FollowTarget {
	targets := followTargets(cache, p.Database, p.Query, p.Headers, p.Column)
	for i := range targets {
		sql, err := followSQL(cache, d, current, &targets[i], p.Row, p.TypedNulls)
		if err != nil {
			targets[i].Error = err.Error()
		} else {
			targets[i].SQL = sql
		}
	}
	return targets
}

func (s *Server) follow(p FollowParams) FollowResult {
	s.mu.Lock()
	cache, status, current := s.cache, s.status.Status, s.init.Database
	var d dialect.Dialect
	if s.conn != nil {
		d = s.conn.Dialect
	}
	s.mu.Unlock()
	if cache == nil || d == nil {
		return FollowResult{Targets: []FollowTarget{}, SchemaStatus: status}
	}
	return FollowResult{Targets: followCell(cache, d, current, p), SchemaStatus: statusLoaded}
}
