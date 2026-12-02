package lsp

import (
	"reflect"
	"testing"

	"github.com/cristianradulescu/abcql-backend/internal/dialect"
)

// The cases of the former tests/abcql/db/follow_spec.lua.

func ordersCache() *Cache {
	return NewCache(&dialect.Snapshot{
		Databases: []string{"shop", "other"},
		Tables:    map[string][]string{"shop": {"Customers", "orders", "order_items", "invoices"}, "other": {"orders"}},
		Columns: map[string][]dialect.Column{
			"shop.Customers":   cols("id", "int unsigned", "code", "varchar(10)"),
			"shop.orders":      cols("id", "int", "customer_id", "int unsigned"),
			"shop.order_items": cols("order_id", "int", "line", "int", "customer_code", "varchar(10)"),
			"shop.invoices":    cols("order_id", "int", "line", "int", "customer_id", "int unsigned"),
			"other.orders":     cols("id", "int"),
		},
		Constraints: map[string]*dialect.Constraints{
			"shop.orders": {PrimaryKey: []string{"id"}, ForeignKeys: []dialect.ForeignKey{
				fk("customer_id", "customers", "id", "fk_cust"),
			}},
			"shop.order_items": {PrimaryKey: []string{"order_id", "line"}, ForeignKeys: []dialect.ForeignKey{
				fk("order_id", "orders", "id", "fk_order"),
				fk("customer_code", "Customers", "code", "fk_code"),
			}},
			"shop.invoices": {PrimaryKey: []string{}, ForeignKeys: []dialect.ForeignKey{
				fk("order_id", "order_items", "order_id", "fk_item"),
				fk("line", "order_items", "line", "fk_item"),
				fk("customer_id", "Customers", "id", "fk_inv_cust"),
			}},
		},
	})
}

func TestFollowTargets(t *testing.T) {
	cache := ordersCache()
	targets := followTargets(cache, "shop", "SELECT * FROM orders WHERE id > 3", []string{"id", "customer_id"}, 1)
	want := []FollowTarget{{
		Label: "orders.customer_id → Customers.id", Database: "shop", Table: "orders",
		RefDatabase: "shop", RefTable: "Customers", Columns: []string{"customer_id"}, RefColumns: []string{"id"},
		ColIndices: []int{1},
	}}
	if !reflect.DeepEqual(targets, want) {
		t.Errorf("got %+v", targets)
	}

	if got := followTargets(cache, "shop", "SELECT * FROM orders", []string{"id", "customer_id"}, 0); len(got) != 0 {
		t.Errorf("not a foreign key: %+v", got)
	}
	if got := followTargets(cache, "shop", "SELECT * FROM customers", []string{"customer_id"}, 0); len(got) != 0 {
		t.Errorf("table not in the query: %+v", got)
	}

	sql := "SELECT * FROM invoices"
	if got := followTargets(cache, "shop", sql, []string{"order_id", "customer_id"}, 0); len(got) != 0 {
		t.Errorf("composite key without all its columns: %+v", got)
	}
	got := followTargets(cache, "shop", sql, []string{"line", "order_id", "customer_id"}, 1)
	if len(got) != 1 || !reflect.DeepEqual(got[0].Columns, []string{"order_id", "line"}) || !reflect.DeepEqual(got[0].ColIndices, []int{1, 0}) {
		t.Errorf("composite key: %+v", got)
	}

	sql = "SELECT o.customer_id FROM orders o JOIN invoices i ON i.order_id = o.id"
	if got := followTargets(cache, "shop", sql, []string{"customer_id"}, 0); len(got) != 1 {
		t.Errorf("same referenced row listed once: %+v", got)
	}

	sql = "SELECT * FROM order_items JOIN invoices USING (order_id, line)"
	got = followTargets(cache, "shop", sql, []string{"order_id", "line", "customer_code"}, 0)
	var labels []string
	for _, tg := range got {
		labels = append(labels, tg.Label)
	}
	if want := []string{"order_items.order_id → orders.id", "invoices.(order_id, line) → order_items.(order_id, line)"}; !reflect.DeepEqual(labels, want) {
		t.Errorf("labels: %v", labels)
	}
}

func TestFollowSQL(t *testing.T) {
	cache := ordersCache()
	d := dialect.MySQL{}
	build := func(current, sql string, headers []string, col int, row ...any) (string, string) {
		target := followTargets(cache, "shop", sql, headers, col)[0]
		out, err := followSQL(cache, d, current, &target, row, false)
		if err != nil {
			return "", err.Error()
		}
		return out, ""
	}
	cases := []struct {
		name, current, sql string
		headers            []string
		col                int
		row                []any
		want, err          string
	}{
		{"bare number", "shop", "SELECT * FROM orders", []string{"id", "customer_id"}, 1, []any{"7", "42"},
			"SELECT * FROM `Customers` WHERE `id` = 42", ""},
		{"quoted string", "shop", "SELECT * FROM order_items", []string{"order_id", "customer_code"}, 1, []any{"1", "O'Brien"},
			"SELECT * FROM `Customers` WHERE `code` = 'O''Brien'", ""},
		{"backslash can't end the literal", "shop", "SELECT * FROM order_items", []string{"order_id", "customer_code"}, 1,
			[]any{"1", `\' OR 1=1 -- `}, "SELECT * FROM `Customers` WHERE `code` = '\\\\'' OR 1=1 -- '", ""},
		{"composite key", "shop", "SELECT * FROM invoices", []string{"order_id", "line"}, 0, []any{"5", "2"},
			"SELECT * FROM `order_items` WHERE `order_id` = 5 AND `line` = 2", ""},
		{"other database", "other", "SELECT * FROM orders", []string{"id", "customer_id"}, 1, []any{"7", "42"},
			"SELECT * FROM `shop`.`Customers` WHERE `id` = 42", ""},
		{"NULL key", "shop", "SELECT * FROM orders", []string{"id", "customer_id"}, 1, []any{"7", "NULL"},
			"", "customer_id is NULL, it references nothing"},
		{"null cell", "shop", "SELECT * FROM orders", []string{"id", "customer_id"}, 1, []any{"7", nil},
			"", "customer_id is NULL, it references nothing"},
	}
	for _, c := range cases {
		got, err := build(c.current, c.sql, c.headers, c.col, c.row...)
		if got != c.want || err != c.err {
			t.Errorf("%s: got %q, %q", c.name, got, err)
		}
	}
}

func TestFollowRequest(t *testing.T) {
	s := testServer(t, "")
	s.cache = ordersCache()
	res := s.follow(FollowParams{Query: "SELECT * FROM orders", Database: "shop", Headers: []string{"id", "customer_id"},
		Column: 1, Row: []any{"7", "42"}})
	if res.SchemaStatus != statusLoaded || len(res.Targets) != 1 || res.Targets[0].SQL != "SELECT * FROM `Customers` WHERE `id` = 42" {
		t.Errorf("got %+v", res)
	}

	// A text 'NULL' key is followed when the row's NULLs are typed; null is still NULL.
	res = s.follow(FollowParams{Query: "SELECT * FROM orders", Database: "shop", Headers: []string{"id", "customer_id"},
		Column: 1, Row: []any{"7", "NULL"}, TypedNulls: true})
	if len(res.Targets) != 1 || res.Targets[0].SQL != "SELECT * FROM `Customers` WHERE `id` = 'NULL'" {
		t.Errorf("typed text NULL: %+v", res)
	}
	res = s.follow(FollowParams{Query: "SELECT * FROM orders", Database: "shop", Headers: []string{"id", "customer_id"},
		Column: 1, Row: []any{"7", nil}, TypedNulls: true})
	if len(res.Targets) != 1 || res.Targets[0].Error != "customer_id is NULL, it references nothing" {
		t.Errorf("typed NULL: %+v", res)
	}

	s.cache = nil
	s.status = SchemaStatus{Status: statusLoading}
	res = s.follow(FollowParams{Query: "SELECT * FROM orders", Headers: []string{"customer_id"}, Row: []any{"1"}})
	if res.SchemaStatus != statusLoading || res.Targets == nil || len(res.Targets) != 0 {
		t.Errorf("without a schema: %+v", res)
	}
}
