package sqltext

import "testing"

func message(sql string) string {
	if d := Dangerous(sql); d != nil {
		return d.Message
	}
	return ""
}

func TestDangerousMessages(t *testing.T) {
	cases := map[string]string{
		// UPDATE/DELETE without a top-level WHERE
		"DELETE FROM orders":                                 "DELETE without WHERE affects every row in orders",
		"update t set a = 1":                                 "UPDATE without WHERE affects every row in t",
		"delete from `shop`.`orders`":                        "DELETE without WHERE affects every row in `shop`.`orders`",
		"DELETE FROM t WHERE id = 1":                         "",
		"update t set a = 1\nwhere id in (select id from u)": "",
		// literal always-true conditions
		"DELETE FROM t WHERE 1":              "DELETE with WHERE 1 affects every row in t",
		"DELETE FROM t WHERE 1=1 AND id = 2": "",
		"DELETE FROM t WHERE (1=1)":          "",
		"DELETE FROM t WHERE 2 > 1":          "",
		// LIMIT without WHERE, with an accurate row count
		"DELETE FROM t LIMIT 5":              "DELETE without WHERE affects up to 5 arbitrary rows in t",
		"DELETE FROM t WHERE 1 = 1 LIMIT 5":  "DELETE with WHERE 1=1 affects up to 5 arbitrary rows in t",
		"DELETE FROM t ORDER BY id LIMIT 10": "DELETE without WHERE affects up to 10 rows in t",
		"UPDATE t SET a = 1 LIMIT ?":         "UPDATE without WHERE affects arbitrary rows (LIMIT) in t",
		// TRUNCATE but not DROP or other statements
		"TRUNCATE TABLE logs": "TRUNCATE removes every row in logs",
		"DROP TABLE t":        "",
		"INSERT INTO t VALUES (1) ON DUPLICATE KEY UPDATE a = 1": "",
		"SELECT * FROM t": "",
		"":                "",
	}
	for sql, want := range cases {
		if got := message(sql); got != want {
			t.Errorf("Dangerous(%q) = %q, want %q", sql, got, want)
		}
	}
}

func TestDangerousFlagged(t *testing.T) {
	for _, sql := range []string{
		// WHERE in subqueries, strings and comments doesn't count
		"UPDATE t SET a = (SELECT x FROM y WHERE z = 1)",
		"UPDATE t SET a = 'where' -- where\n/* where */",
		// always-true conditions
		"DELETE FROM t WHERE 1 = 1 LIMIT 3",
		"update t set a = 1 where true",
		// joins that don't restrict the target
		"UPDATE a CROSS JOIN b SET a.x = 1",
		"UPDATE a JOIN b SET a.x = 1",
		"UPDATE a LEFT JOIN b ON a.id = b.id SET a.x = 1",
		"DELETE a FROM a LEFT OUTER JOIN b ON a.id = b.id",
	} {
		if Dangerous(sql) == nil {
			t.Errorf("Dangerous(%q) = nil, want a danger", sql)
		}
	}
}

func TestDangerousNotFlagged(t *testing.T) {
	for _, sql := range []string{
		"WITH x AS (SELECT 1) DELETE FROM t WHERE id IN (SELECT * FROM x)",
		// restricted by an inner join
		"UPDATE a JOIN b ON a.id = b.id SET a.x = b.y",
		"UPDATE a INNER JOIN b USING (id) SET a.x = 1",
		"UPDATE a STRAIGHT_JOIN b ON a.id = b.id SET a.x = 1",
		"DELETE t FROM t JOIN u ON t.id = u.id",
		"DELETE FROM a USING a JOIN b ON a.id = b.id",
		"DELETE t FROM t JOIN u ON t.id = u.id WHERE 1=1",
	} {
		if d := Dangerous(sql); d != nil {
			t.Errorf("Dangerous(%q) = %+v, want nil", sql, d)
		}
	}
}

func TestDangerousDetails(t *testing.T) {
	cases := []struct {
		sql     string
		keyword string
		table   string
		pos     int
	}{
		{"WITH x AS (SELECT 1 WHERE 1) DELETE FROM t", "DELETE", "t", 30},
		{"UPDATE a, b SET a.x = b.y", "UPDATE", "a", 1},
		{"DELETE FROM a USING a, b", "DELETE", "a", 1},
		{"UPDATE LOW_PRIORITY IGNORE t SET a = 1", "UPDATE", "t", 1},
		{"UPDATE OR REPLACE t SET a = 1", "UPDATE", "t", 1},
		{"truncate logs", "TRUNCATE", "logs", 1},
		{"  /* é */ DELETE FROM t", "DELETE", "t", 12},
	}
	for _, c := range cases {
		d := Dangerous(c.sql)
		if d == nil {
			t.Errorf("Dangerous(%q) = nil", c.sql)
			continue
		}
		if d.Keyword != c.keyword || d.Table != c.table || d.Pos != c.pos {
			t.Errorf("Dangerous(%q) = %+v, want keyword %s table %s pos %d", c.sql, d, c.keyword, c.table, c.pos)
		}
	}
}

func TestFirstDangerous(t *testing.T) {
	if d := FirstDangerous("select 1; delete from t"); d == nil || d.Table != "t" {
		t.Errorf("FirstDangerous = %+v, want the DELETE", d)
	}
	if d := FirstDangerous("-- fix\nUPDATE t SET a = 1"); d == nil || d.Pos != 1 {
		t.Errorf("FirstDangerous = %+v, want pos 1 within the scanned statement", d)
	}
	if d := FirstDangerous("select 1"); d != nil {
		t.Errorf("FirstDangerous = %+v, want nil", d)
	}
}
