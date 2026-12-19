package main

import (
	"bytes"
	"encoding/json"
	"fmt"
	"os"
	"strings"
	"testing"
)

func runSchemaJSON(t *testing.T, req map[string]any) (map[string]any, int) {
	t.Helper()
	body, _ := json.Marshal(req)
	var out bytes.Buffer
	code := run([]string{"schema"}, bytes.NewReader(body), &out, &bytes.Buffer{})
	var resp map[string]any
	if err := json.Unmarshal(out.Bytes(), &resp); err != nil {
		t.Fatalf("failed to decode %q: %v", out.String(), err)
	}
	return resp, code
}

func TestSchemaSQLite(t *testing.T) {
	path := newSQLiteFile(t)
	mustExec(t, path, "CREATE TABLE customers (id INTEGER PRIMARY KEY, email TEXT)")
	mustExec(t, path, "CREATE TABLE orders (id INTEGER PRIMARY KEY, customer_id INTEGER REFERENCES customers(id))")
	base := map[string]any{"engine": "sqlite", "database": path}
	with := func(op string, target map[string]any) map[string]any {
		req := map[string]any{"op": op, "target": target}
		for k, v := range base {
			req[k] = v
		}
		return req
	}

	resp, code := runSchemaJSON(t, with("databases", nil))
	if code != 0 || fmt.Sprint(resp["result"]) != `[map[name:main qualified:"main" system:false]]` {
		t.Errorf("databases = %v (%d)", resp, code)
	}
	resp, _ = runSchemaJSON(t, with("tables", map[string]any{"database": "main"}))
	if got := fmt.Sprint(resp["result"]); !strings.Contains(got, "name:customers") || !strings.Contains(got, "name:orders") {
		t.Errorf("tables = %v", got)
	}
	resp, _ = runSchemaJSON(t, with("constraints", map[string]any{"database": "main", "table": "orders"}))
	if got := fmt.Sprint(resp["result"]); got != "map[foreign_keys:[map[column:customer_id constraint:orders_fk0 ref_column:id ref_table:customers]] primary_key:[id]]" {
		t.Errorf("constraints = %v", got)
	}
	resp, _ = runSchemaJSON(t, with("indexes", map[string]any{"database": "main", "table": "orders"}))
	if got := fmt.Sprint(resp["result"]); got != "[]" {
		t.Errorf("indexes = %v", got)
	}
	resp, code = runSchemaJSON(t, with("snapshot", nil))
	snap, _ := resp["result"].(map[string]any)
	if code != 0 || snap == nil || fmt.Sprint(snap["databases"]) != "[main]" ||
		fmt.Sprint(snap["tables"]) != "map[main:[customers orders]]" || len(snap["columns"].(map[string]any)) != 2 {
		t.Errorf("snapshot = %v (%d)", resp, code)
	}
}

func TestSchemaErrors(t *testing.T) {
	path := newSQLiteFile(t)
	cases := []struct {
		req  map[string]any
		want string
	}{
		{map[string]any{"engine": "sqlite", "database": path, "op": "bogus"}, `unknown schema op "bogus"`},
		{map[string]any{"engine": "sqlite", "database": path, "op": "columns", "target": map[string]any{"database": "main"}}, "needs target.table"},
		{map[string]any{"engine": "postgres", "op": "databases"}, `unsupported engine "postgres"`},
		{map[string]any{"engine": "sqlite", "database": path + ".missing", "op": "databases"}, "does not exist"},
	}
	for _, c := range cases {
		resp, code := runSchemaJSON(t, c.req)
		if code != 1 || !strings.Contains(fmt.Sprint(resp["error"]), c.want) {
			t.Errorf("%v = %v (%d), want an error containing %q", c.req, resp, code, c.want)
		}
	}
}

// Live MySQL: ABCQL_TEST_MYSQL=user:password@127.0.0.1:33060/shop (the docker
// test database, see docker/README.md).
func TestSchemaMySQLLive(t *testing.T) {
	dsn := os.Getenv("ABCQL_TEST_MYSQL")
	if dsn == "" {
		t.Skip("ABCQL_TEST_MYSQL not set")
	}
	var user, pass, host, db string
	var port int
	if _, err := fmt.Sscanf(strings.NewReplacer(":", " ", "@", " ", "/", " ").Replace(dsn), "%s %s %s %d %s", &user, &pass, &host, &port, &db); err != nil {
		t.Fatal(err)
	}
	base := map[string]any{"engine": "mysql", "host": host, "port": port, "user": user, "password": pass, "database": db}
	with := func(op string, target map[string]any) map[string]any {
		req := map[string]any{"op": op, "target": target}
		for k, v := range base {
			req[k] = v
		}
		return req
	}

	resp, code := runSchemaJSON(t, with("databases", nil))
	got := fmt.Sprint(resp["result"])
	if code != 0 || !strings.Contains(got, "name:"+db) || !strings.Contains(got, "name:information_schema qualified:`information_schema` system:true") {
		t.Fatalf("databases = %v (%d)", resp, code)
	}

	resp, _ = runSchemaJSON(t, with("columns", map[string]any{"database": db, "table": "order_items"}))
	if got := fmt.Sprint(resp["result"]); !strings.HasPrefix(got, "[map[name:order_id qualified:`order_items`.`order_id` type:int]") {
		t.Errorf("columns = %v", got)
	}
	resp, _ = runSchemaJSON(t, with("constraints", map[string]any{"database": db, "table": "order_items"}))
	if got := fmt.Sprint(resp["result"]); !strings.Contains(got, "primary_key:[order_id line_no]") || !strings.Contains(got, "ref_table:orders") {
		t.Errorf("constraints = %v", got)
	}
	resp, _ = runSchemaJSON(t, with("indexes", map[string]any{"database": db, "table": "order_items"}))
	if got := fmt.Sprint(resp["result"]); !strings.Contains(got, "name:PRIMARY unique:true") {
		t.Errorf("indexes = %v", got)
	}

	resp, code = runSchemaJSON(t, with("snapshot", nil))
	snap, _ := resp["result"].(map[string]any)
	if code != 0 || snap == nil {
		t.Fatalf("snapshot = %v", resp)
	}
	if errs := snap["errors"].(map[string]any); len(errs) != 0 {
		t.Errorf("snapshot errors = %v", errs)
	}
	cols := snap["columns"].(map[string]any)
	if _, ok := cols[db+".customers"]; !ok {
		t.Errorf("snapshot has no %s.customers columns", db)
	}
	if _, ok := snap["constraints"].(map[string]any)[db+".order_items"]; !ok {
		t.Errorf("snapshot has no %s.order_items constraints", db)
	}
}
