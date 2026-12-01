package dialect

import (
	"context"
	"database/sql"
	"encoding/json"
	"os"
	"path/filepath"
	"reflect"
	"strings"
	"testing"

	_ "modernc.org/sqlite"
)

func TestQuoting(t *testing.T) {
	cases := []struct {
		d     Dialect
		in    string
		ident string
		str   string
	}{
		{MySQL{}, "users", "`users`", "'users'"},
		{MySQL{}, "my`table", "`my``table`", "'my`table'"},
		{MySQL{}, "a``b`", "`a````b```", "'a``b`'"},
		{MySQL{}, "", "``", "''"},
		{MySQL{}, "it's", "`it's`", "'it''s'"},
		{MySQL{}, "''x'", "`''x'`", "'''''x'''"},
		{MySQL{}, "user-table.name", "`user-table.name`", "'user-table.name'"},
		{MySQL{}, `C:\dir`, "`C:\\dir`", `'C:\\dir'`},
		{MySQL{}, `\' OR 1=1 -- `, "`\\' OR 1=1 -- `", `'\\'' OR 1=1 -- '`},
		{SQLite{}, "orders", `"orders"`, "'orders'"},
		{SQLite{}, `my"table`, `"my""table"`, `'my"table'`},
		{SQLite{}, "it's", `"it's"`, "'it''s'"},
		{SQLite{}, `C:\dir`, `"C:\dir"`, `'C:\dir'`},
	}
	for _, c := range cases {
		if got := c.d.QuoteIdent(c.in); got != c.ident {
			t.Errorf("%T.QuoteIdent(%q) = %q, want %q", c.d, c.in, got, c.ident)
		}
		if got := c.d.QuoteString(c.in); got != c.str {
			t.Errorf("%T.QuoteString(%q) = %q, want %q", c.d, c.in, got, c.str)
		}
	}
}

func TestIsSystemDatabase(t *testing.T) {
	for name, want := range map[string]bool{
		"information_schema": true, "PERFORMANCE_SCHEMA": true, "mysql": true, "sys": true,
		"employees": false, "": false,
	} {
		if got := (MySQL{}).IsSystemDatabase(name); got != want {
			t.Errorf("MySQL.IsSystemDatabase(%q) = %v", name, got)
		}
	}
	if (SQLite{}).IsSystemDatabase("main") {
		t.Error("SQLite has no system schemas")
	}
}

func TestFor(t *testing.T) {
	for engine, want := range map[string]Dialect{"": MySQL{}, "mysql": MySQL{}, "sqlite": SQLite{}} {
		if d, err := For(engine); err != nil || d != want {
			t.Errorf("For(%q) = %v, %v", engine, d, err)
		}
	}
	if _, err := For("postgres"); err == nil {
		t.Error("For(postgres) gave no error")
	}
}

// openSQLite opens a fresh database file with the given statements run.
func openSQLite(t *testing.T, stmts ...string) *sql.DB {
	t.Helper()
	path := filepath.Join(t.TempDir(), "test.db")
	db, err := sql.Open("sqlite", path+"?_pragma=foreign_keys(1)")
	if err != nil {
		t.Fatal(err)
	}
	db.SetMaxOpenConns(1) // ATTACH is per connection
	t.Cleanup(func() { db.Close() })
	for _, s := range stmts {
		if _, err := db.Exec(s); err != nil {
			t.Fatalf("%s: %v", s, err)
		}
	}
	return db
}

func asJSON(v any) string {
	var b strings.Builder
	enc := json.NewEncoder(&b)
	enc.SetEscapeHTML(false)
	_ = enc.Encode(v)
	return strings.TrimSuffix(b.String(), "\n")
}

func check(t *testing.T, what string, got any, err error, want string) {
	t.Helper()
	if err != nil {
		t.Fatalf("%s: %v", what, err)
	}
	if g := asJSON(got); g != want {
		t.Errorf("%s =\n  %s\nwant\n  %s", what, g, want)
	}
}

var shop = []string{
	"CREATE TABLE customers (id INTEGER PRIMARY KEY, email TEXT UNIQUE, avatar BLOB)",
	"CREATE TABLE orders (id INTEGER PRIMARY KEY, customer_id INTEGER REFERENCES customers, placed DATE)",
	"CREATE TABLE lines (order_id INTEGER, line INTEGER, sku, PRIMARY KEY (order_id, line), FOREIGN KEY (order_id) REFERENCES orders(id))",
	"CREATE TABLE notes (a INTEGER, b INTEGER, FOREIGN KEY (a, b) REFERENCES lines(order_id, line))",
	"CREATE INDEX idx_orders_placed ON orders(placed, customer_id)",
	"CREATE INDEX idx_expr ON customers(lower(email))",
	"CREATE VIEW big_orders AS SELECT * FROM orders",
}

func TestSQLiteIntrospection(t *testing.T) {
	db := openSQLite(t, shop...)
	d, ctx := SQLite{}, context.Background()

	dbs, err := d.Databases(ctx, db, "/path/ignored.db")
	check(t, "Databases", dbs, err, `[{"name":"main","system":false,"qualified":"\"main\""}]`)

	tables, err := d.Tables(ctx, db, "main")
	check(t, "Tables", tables, err, `[{"name":"big_orders","type":"view","qualified":"\"main\".\"big_orders\""},`+
		`{"name":"customers","type":"table","qualified":"\"main\".\"customers\""},`+
		`{"name":"lines","type":"table","qualified":"\"main\".\"lines\""},`+
		`{"name":"notes","type":"table","qualified":"\"main\".\"notes\""},`+
		`{"name":"orders","type":"table","qualified":"\"main\".\"orders\""}]`)

	cols, err := d.Columns(ctx, db, "main", "lines")
	check(t, "Columns", cols, err, `[{"name":"order_id","type":"INTEGER","qualified":"\"lines\".\"order_id\""},`+
		`{"name":"line","type":"INTEGER","qualified":"\"lines\".\"line\""},`+
		`{"name":"sku","type":"","qualified":"\"lines\".\"sku\""}]`)

	all, err := d.AllColumns(ctx, db, "main")
	check(t, "AllColumns[orders]", all["orders"], err,
		`[{"name":"id","type":"INTEGER"},{"name":"customer_id","type":"INTEGER"},{"name":"placed","type":"DATE"}]`)
	if len(all) != 5 {
		t.Errorf("AllColumns has %d tables, want 5 (views included)", len(all))
	}

	// `REFERENCES customers` without a column resolves to the parent's primary key.
	c, err := d.Constraints(ctx, db, "main", "orders")
	check(t, "Constraints(orders)", c, err,
		`{"primary_key":["id"],"foreign_keys":[{"column":"customer_id","ref_table":"customers","ref_column":"id","constraint":"orders_fk0"}]}`)
	c, err = d.Constraints(ctx, db, "main", "notes")
	check(t, "Constraints(notes)", c, err,
		`{"primary_key":[],"foreign_keys":[{"column":"a","ref_table":"lines","ref_column":"order_id","constraint":"notes_fk0"},`+
			`{"column":"b","ref_table":"lines","ref_column":"line","constraint":"notes_fk0"}]}`)
	c, err = d.Constraints(ctx, db, "main", "big_orders")
	check(t, "Constraints(view)", c, err, `{"primary_key":[],"foreign_keys":[]}`)

	allc, err := d.AllConstraints(ctx, db, "main")
	check(t, "AllConstraints[lines]", allc["lines"], err,
		`{"primary_key":["order_id","line"],"foreign_keys":[{"column":"order_id","ref_table":"orders","ref_column":"id","constraint":"lines_fk0"}]}`)
	if _, ok := allc["big_orders"]; ok {
		t.Error("a table without key constraints has an entry")
	}

	idx, err := d.Indexes(ctx, db, "main", "orders")
	check(t, "Indexes(orders)", idx, err, `[{"name":"idx_orders_placed","columns":["placed","customer_id"],"unique":false}]`)
	idx, err = d.Indexes(ctx, db, "main", "customers")
	check(t, "Indexes(customers)", idx, err,
		`[{"name":"idx_expr","columns":["<expr>"],"unique":false},{"name":"sqlite_autoindex_customers_1","columns":["email"],"unique":true}]`)
	idx, err = d.Indexes(ctx, db, "main", "big_orders")
	check(t, "Indexes(view)", idx, err, `[]`)
}

func TestSQLiteNamesAreBoundNotSpliced(t *testing.T) {
	db := openSQLite(t, `CREATE TABLE "it's ""odd""" (x INT)`)
	d, ctx := SQLite{}, context.Background()
	cols, err := d.Columns(ctx, db, "main", `it's "odd"`)
	check(t, "Columns", cols, err, `[{"name":"x","type":"INT","qualified":"\"it's \"\"odd\"\"\".\"x\""}]`)
	tables, err := d.Tables(ctx, db, `ma"in`)
	if err == nil {
		t.Errorf("Tables of a missing schema = %v, want an error", tables)
	}
}

func TestSnapshotPartialFailure(t *testing.T) {
	db := openSQLite(t, shop...)
	snap, err := TakeSnapshot(context.Background(), SQLite{}, db, "", SnapshotOptions{Only: []string{"main", "nope"}})
	if err != nil {
		t.Fatal(err)
	}
	if len(snap.Tables["main"]) != 5 || len(snap.Columns["main.orders"]) != 3 {
		t.Errorf("main did not load: tables %v", snap.Tables["main"])
	}
	if got := asJSON(snap.Constraints["main.orders"].PrimaryKey); got != `["id"]` {
		t.Errorf("constraints = %s", got)
	}
	if msg := snap.Errors["nope"]; msg == "" || msg[:41] != "Failed to load tables for database 'nope'" {
		t.Errorf("errors = %v", snap.Errors)
	}
	if _, ok := snap.Errors["main"]; ok {
		t.Errorf("main reported an error: %v", snap.Errors)
	}
}

func TestSnapshotListsDatabasesAndFillsEveryTable(t *testing.T) {
	db := openSQLite(t, "CREATE TABLE a (x INT)", "CREATE VIEW v AS SELECT 1 AS one")
	snap, err := TakeSnapshot(context.Background(), SQLite{}, db, "", SnapshotOptions{})
	if err != nil {
		t.Fatal(err)
	}
	if !reflect.DeepEqual(snap.Databases, []string{"main"}) || !reflect.DeepEqual(snap.Tables["main"], []string{"a", "v"}) {
		t.Errorf("snapshot = %s", asJSON(snap))
	}
	if snap.Columns["main.v"] == nil || snap.LoadedAt == 0 {
		t.Errorf("snapshot = %s", asJSON(snap))
	}
	b := asJSON(snap)
	for _, null := range []string{`"errors":null`, `"constraints":null`, `:null`} {
		if strings.Contains(b, null) {
			t.Errorf("snapshot JSON has %s: %s", null, b)
		}
	}
}

// TestMySQLQueriesOnFakeInformationSchema runs the MySQL dialect's SQL text
// against a SQLite file attached as INFORMATION_SCHEMA with the same columns,
// checking the queries and the row mapping without a server.
func TestMySQLQueriesOnFakeInformationSchema(t *testing.T) {
	is := filepath.Join(t.TempDir(), "is.db")
	if err := os.WriteFile(is, nil, 0o600); err != nil {
		t.Fatal(err)
	}
	db := openSQLite(t,
		"ATTACH DATABASE '"+is+"' AS INFORMATION_SCHEMA",
		"CREATE TABLE INFORMATION_SCHEMA.TABLES (TABLE_SCHEMA, TABLE_NAME, TABLE_TYPE)",
		"CREATE TABLE INFORMATION_SCHEMA.COLUMNS (TABLE_SCHEMA, TABLE_NAME, COLUMN_NAME, COLUMN_TYPE, ORDINAL_POSITION)",
		"CREATE TABLE INFORMATION_SCHEMA.KEY_COLUMN_USAGE (TABLE_SCHEMA, TABLE_NAME, COLUMN_NAME, CONSTRAINT_NAME, REFERENCED_TABLE_NAME, REFERENCED_COLUMN_NAME, ORDINAL_POSITION)",
		"CREATE TABLE INFORMATION_SCHEMA.TABLE_CONSTRAINTS (TABLE_SCHEMA, TABLE_NAME, CONSTRAINT_NAME, CONSTRAINT_TYPE)",
		"CREATE TABLE INFORMATION_SCHEMA.STATISTICS (TABLE_SCHEMA, TABLE_NAME, INDEX_NAME, COLUMN_NAME, NON_UNIQUE, SEQ_IN_INDEX)",
		`INSERT INTO INFORMATION_SCHEMA.TABLES VALUES ('shop','orders','BASE TABLE'), ('shop','v_orders','VIEW'),
			('other','x','BASE TABLE'), ('shop','customers','BASE TABLE')`,
		`INSERT INTO INFORMATION_SCHEMA.COLUMNS VALUES ('shop','orders','placed','date',3), ('shop','orders','id','int',1),
			('shop','orders','customer_id','int unsigned',2), ('shop','customers','id','int',1), ('other','x','y','int',1)`,
		`INSERT INTO INFORMATION_SCHEMA.TABLE_CONSTRAINTS VALUES ('shop','orders','PRIMARY','PRIMARY KEY'),
			('shop','orders','fk_cust','FOREIGN KEY'), ('shop','customers','PRIMARY','PRIMARY KEY'), ('shop','customers','uq_email','UNIQUE')`,
		`INSERT INTO INFORMATION_SCHEMA.KEY_COLUMN_USAGE VALUES ('shop','orders','id','PRIMARY',NULL,NULL,1),
			('shop','orders','customer_id','fk_cust','customers','id',1), ('shop','customers','id','PRIMARY',NULL,NULL,1),
			('shop','customers','email','uq_email',NULL,NULL,1)`,
		`INSERT INTO INFORMATION_SCHEMA.STATISTICS VALUES ('shop','orders','idx_placed','customer_id',1,2),
			('shop','orders','idx_placed','placed',1,1), ('shop','orders','PRIMARY','id',0,1), ('shop','orders','idx_fn',NULL,1,1)`,
	)
	d, ctx := MySQL{}, context.Background()

	tables, err := d.Tables(ctx, db, "shop")
	check(t, "Tables", tables, err, "[{\"name\":\"customers\",\"type\":\"table\",\"qualified\":\"`shop`.`customers`\"},"+
		"{\"name\":\"orders\",\"type\":\"table\",\"qualified\":\"`shop`.`orders`\"},"+
		"{\"name\":\"v_orders\",\"type\":\"view\",\"qualified\":\"`shop`.`v_orders`\"}]")

	cols, err := d.Columns(ctx, db, "shop", "orders")
	check(t, "Columns", cols, err, "[{\"name\":\"id\",\"type\":\"int\",\"qualified\":\"`orders`.`id`\"},"+
		"{\"name\":\"customer_id\",\"type\":\"int unsigned\",\"qualified\":\"`orders`.`customer_id`\"},"+
		"{\"name\":\"placed\",\"type\":\"date\",\"qualified\":\"`orders`.`placed`\"}]")

	all, err := d.AllColumns(ctx, db, "shop")
	check(t, "AllColumns", all, err,
		`{"customers":[{"name":"id","type":"int"}],"orders":[{"name":"id","type":"int"},{"name":"customer_id","type":"int unsigned"},{"name":"placed","type":"date"}]}`)

	c, err := d.Constraints(ctx, db, "shop", "orders")
	check(t, "Constraints", c, err,
		`{"primary_key":["id"],"foreign_keys":[{"column":"customer_id","ref_table":"customers","ref_column":"id","constraint":"fk_cust"}]}`)

	allc, err := d.AllConstraints(ctx, db, "shop")
	check(t, "AllConstraints", allc, err,
		`{"customers":{"primary_key":["id"],"foreign_keys":[]},"orders":{"primary_key":["id"],"foreign_keys":[{"column":"customer_id","ref_table":"customers","ref_column":"id","constraint":"fk_cust"}]}}`)

	idx, err := d.Indexes(ctx, db, "shop", "orders")
	check(t, "Indexes", idx, err, `[{"name":"PRIMARY","columns":["id"],"unique":true},`+
		`{"name":"idx_fn","columns":["<expr>"],"unique":false},`+
		`{"name":"idx_placed","columns":["placed","customer_id"],"unique":false}]`)
}
