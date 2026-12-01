package sqltext

import (
	"reflect"
	"testing"
)

func TestTableNames(t *testing.T) {
	cases := map[string][]string{
		"SELECT * FROM users":                                                 {"users"},
		"SELECT * FROM users JOIN orders":                                     {"users", "orders"},
		"SELECT * FROM mydb.users":                                            {"users"},
		"SELECT * FROM users JOIN orders JOIN products":                       {"users", "orders", "products"},
		"select * from users":                                                 {"users"},
		"SELECT 1":                                                            {},
		"SELECT * FROM `shop`.`Orders` o JOIN orders x":                       {"Orders"},
		"INSERT INTO t SELECT * FROM u":                                       {"u", "t"},
		"UPDATE a.b.c SET x = 1":                                              {"c"},
		"WITH c AS (SELECT * FROM t) SELECT * FROM c":                         {"t"},
		"WITH a AS (SELECT 1), b AS (SELECT * FROM a) SELECT * FROM b JOIN x": {"x"},
		"SELECT * FROM (SELECT 1) d":                                          {},
		"SELECT * FROMx t":                                                    {},
		"SELECT * FROM\n\tt":                                                  {"t"},
		"SELECT xfrom t":                                                      {},
	}
	for sql, want := range cases {
		if got := TableNames(sql); !reflect.DeepEqual(got, want) {
			t.Errorf("TableNames(%q) = %q, want %q", sql, got, want)
		}
	}
}

func TestCTENames(t *testing.T) {
	cases := map[string][]string{
		"WITH a AS (SELECT (1)), `b` as (SELECT 2) SELECT 1": {"a", "b"},
		"WITH RECURSIVE r(n) AS (SELECT 1) SELECT * FROM r":  {},
		"SELECT 1": {},
	}
	for sql, want := range cases {
		if got := CTENames(sql); !reflect.DeepEqual(got, want) {
			t.Errorf("CTENames(%q) = %q, want %q", sql, got, want)
		}
	}
}
