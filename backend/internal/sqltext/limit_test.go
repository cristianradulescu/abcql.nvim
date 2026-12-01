package sqltext

import (
	"fmt"
	"testing"
)

func sent(sql string) string {
	out, _ := ApplyLimit(sql, 100)
	return out
}

func TestApplyLimitAdds(t *testing.T) {
	cases := map[string]string{
		// a plain SELECT
		"SELECT * FROM t WHERE a = 1": "SELECT * FROM t WHERE a = 1 LIMIT 100",
		// after a trailing string or ORDER BY
		"select * from t where a = 'x'":     "select * from t where a = 'x' LIMIT 100",
		"select * from t order by `a` desc": "select * from t order by `a` desc LIMIT 100",
		// WITH ... SELECT
		"WITH c AS (SELECT * FROM t LIMIT 5) SELECT * FROM c":                             "WITH c AS (SELECT * FROM t LIMIT 5) SELECT * FROM c LIMIT 100",
		"WITH RECURSIVE r(n) AS (SELECT 1 UNION ALL SELECT n + 1 FROM r) SELECT n FROM r": "WITH RECURSIVE r(n) AS (SELECT 1 UNION ALL SELECT n + 1 FROM r) SELECT n FROM r LIMIT 100",
		// a top-level UNION
		"SELECT a FROM t UNION SELECT b FROM u": "SELECT a FROM t UNION SELECT b FROM u LIMIT 100",
		// the only LIMIT is nested
		"SELECT * FROM t WHERE id IN (SELECT id FROM u LIMIT 3)": "SELECT * FROM t WHERE id IN (SELECT id FROM u LIMIT 3) LIMIT 100",
		"SELECT * FROM (SELECT * FROM u LIMIT 3) d":              "SELECT * FROM (SELECT * FROM u LIMIT 3) d LIMIT 100",
		"SELECT a FROM t UNION (SELECT b FROM u LIMIT 5)":        "SELECT a FROM t UNION (SELECT b FROM u LIMIT 5) LIMIT 100",
		// LIMIT in strings, identifiers and comments is ignored
		"SELECT 'limit 5' FROM t":       "SELECT 'limit 5' FROM t LIMIT 100",
		"SELECT `limit` FROM t":         "SELECT `limit` FROM t LIMIT 100",
		"SELECT t.limit FROM t":         "SELECT t.limit FROM t LIMIT 100",
		"SELECT a /* LIMIT 5 */ FROM t": "SELECT a /* LIMIT 5 */ FROM t LIMIT 100",
		"SELECT a -- LIMIT 5\nFROM t":   "SELECT a -- LIMIT 5\nFROM t LIMIT 100",
		"SELECT a FROM t # LIMIT 5":     "SELECT a FROM t LIMIT 100 # LIMIT 5",
		// before a trailing semicolon or comment
		"SELECT * FROM t;":             "SELECT * FROM t LIMIT 100;",
		"SELECT * FROM t -- all of it": "SELECT * FROM t LIMIT 100 -- all of it",
		"SELECT * FROM t /* c */":      "SELECT * FROM t LIMIT 100 /* c */",
		"SELECT * FROM t; -- done":     "SELECT * FROM t LIMIT 100; -- done",
		// before a locking clause and its options
		"SELECT * FROM t FOR UPDATE":            "SELECT * FROM t LIMIT 100 FOR UPDATE",
		"SELECT * FROM t FOR SHARE NOWAIT":      "SELECT * FROM t LIMIT 100 FOR SHARE NOWAIT",
		"SELECT * FROM t LOCK IN SHARE MODE":    "SELECT * FROM t LIMIT 100 LOCK IN SHARE MODE",
		"SELECT * FROM t FOR UPDATE NOWAIT":     "SELECT * FROM t LIMIT 100 FOR UPDATE NOWAIT",
		"SELECT * FROM t FOR SHARE SKIP LOCKED": "SELECT * FROM t LIMIT 100 FOR SHARE SKIP LOCKED",
		"SELECT * FROM t FOR UPDATE OF t":       "SELECT * FROM t LIMIT 100 FOR UPDATE OF t",
		// a lock column is a column
		"SELECT id, lock FROM jobs":                "SELECT id, lock FROM jobs LIMIT 100",
		"SELECT lock FROM jobs WHERE lock = 1":     "SELECT lock FROM jobs WHERE lock = 1 LIMIT 100",
		"SELECT lock FROM jobs LOCK IN SHARE MODE": "SELECT lock FROM jobs LIMIT 100 LOCK IN SHARE MODE",
		// before a comment that precedes a locking clause
		"SELECT * FROM t -- note\nFOR UPDATE":           "SELECT * FROM t LIMIT 100 -- note\nFOR UPDATE",
		"SELECT * FROM t # note\nFOR UPDATE":            "SELECT * FROM t LIMIT 100 # note\nFOR UPDATE",
		"SELECT * FROM t /* note */ FOR UPDATE":         "SELECT * FROM t LIMIT 100 /* note */ FOR UPDATE",
		"SELECT * FROM t -- note\nLOCK IN SHARE MODE":   "SELECT * FROM t LIMIT 100 -- note\nLOCK IN SHARE MODE",
		"SELECT * FROM t # note\nLOCK IN SHARE MODE":    "SELECT * FROM t LIMIT 100 # note\nLOCK IN SHARE MODE",
		"SELECT * FROM t /* note */ LOCK IN SHARE MODE": "SELECT * FROM t LIMIT 100 /* note */ LOCK IN SHARE MODE",
		// variables, numbers and multi-byte text
		"SELECT @a, 1.5e3 FROM t": "SELECT @a, 1.5e3 FROM t LIMIT 100",
		"SELECT 'é' FROM t":       "SELECT 'é' FROM t LIMIT 100",
	}
	for sql, want := range cases {
		out, status := ApplyLimit(sql, 100)
		if out != want || status != LimitAdded {
			t.Errorf("ApplyLimit(%q) = %q, %q; want %q, added", sql, out, status, want)
		}
	}
}

func TestApplyLimitAfterIndexHints(t *testing.T) {
	for _, hint := range []string{"USE", "FORCE", "IGNORE"} {
		for _, kind := range []string{"INDEX", "KEY"} {
			for _, target := range []string{"JOIN", "ORDER BY", "GROUP BY"} {
				sql := fmt.Sprintf("SELECT * FROM t %s %s FOR %s (i) WHERE a = 1", hint, kind, target)
				if got := sent(sql); got != sql+" LIMIT 100" {
					t.Errorf("ApplyLimit(%q) = %q", sql, got)
				}
				if got := sent(sql + " FOR UPDATE"); got != sql+" LIMIT 100 FOR UPDATE" {
					t.Errorf("ApplyLimit(%q FOR UPDATE) = %q", sql, got)
				}
			}
		}
	}
}

func TestApplyLimitExplicit(t *testing.T) {
	for _, sql := range []string{
		"SELECT * FROM titles LIMIT 1000000",
		"SELECT * FROM t LIMIT 10 OFFSET 20",
		"SELECT * FROM t LIMIT 20, 10",
		"WITH c AS (SELECT 1) SELECT * FROM c LIMIT 5",
		"SELECT a FROM t UNION SELECT b FROM u LIMIT 5",
		"(SELECT * FROM t LIMIT 5000)",
		"SELECT * FROM t LIMIT 5 FOR UPDATE",
		"select * from t limit 5;",
	} {
		out, status := ApplyLimit(sql, 100)
		if out != sql || status != LimitExplicit {
			t.Errorf("ApplyLimit(%q) = %q, %q; want unchanged, explicit", sql, out, status)
		}
		if !HasLimit(sql) {
			t.Errorf("HasLimit(%q) = false", sql)
		}
	}
}

func TestApplyLimitLeavesAlone(t *testing.T) {
	for _, sql := range []string{
		// statements other than SELECT
		"SHOW TABLES",
		"EXPLAIN SELECT * FROM t",
		"DELETE FROM t WHERE a IN (SELECT a FROM u)",
		"INSERT INTO t SELECT * FROM u",
		"CALL p()",
		"VALUES (1), (2)",
		"WITH c AS (SELECT 1) DELETE FROM t WHERE a IN (SELECT * FROM c)",
		// SELECT ... INTO
		"SELECT a INTO @x FROM t",
		"SELECT * FROM t INTO OUTFILE '/tmp/t.csv'",
		// several statements, unbalanced parentheses and wrapped queries
		"SELECT 1; SELECT 2",
		"SELECT (1",
		"SELECT 1)",
		"(SELECT a FROM t) UNION (SELECT b FROM u)",
		"",
		";",
	} {
		out, status := ApplyLimit(sql, 100)
		if out != sql || status != "" {
			t.Errorf("ApplyLimit(%q) = %q, %q; want unchanged, no status", sql, out, status)
		}
	}
}

func TestApplyLimitDisabled(t *testing.T) {
	if out, status := ApplyLimit("SELECT 1", 0); out != "SELECT 1" || status != "" {
		t.Errorf("ApplyLimit(SELECT 1, 0) = %q, %q", out, status)
	}
	if _, status := ApplyLimit("SELECT 1 LIMIT 5", 0); status != LimitExplicit {
		t.Errorf("explicit LIMIT with auto-LIMIT off: status %q", status)
	}
}
